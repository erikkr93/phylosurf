import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:sqlite3/sqlite3.dart';

import '../scanner/ocr_models.dart';
import 'dmp_parser.dart';
import 'fuzzy_scorer.dart';
import 'models.dart';
import 'taxon_filter.dart';

final RegExp _whitespacePattern = RegExp(r'\s+');
final RegExp _squareBracketsPattern = RegExp(r'[\[\]]');
final RegExp _abbreviatedBinomialPattern = RegExp(
  r'^([A-Za-z])(?:\.\s*|\s+)([A-Za-z]{3,})$',
);
final RegExp _asciiLettersOnlyPattern = RegExp(r'^[A-Za-z]+$');
final RegExp _taxIdPrefixPattern = RegExp(
  r'^(?:taxid\s*:|ncbi\s*:|#)\s*',
  caseSensitive: false,
);
final RegExp _asciiDigitsPattern = RegExp(r'^\d+$');

class TaxonomyRepository {
  TaxonomyRepository(this.db, {this.dbPath = ''});

  static final int _speciesRankOrder = taxonomicRankOrder('species')!;
  static const int _scanExactBatchSize = 200;
  static const int _maxAbbreviatedQueriesPerFrame = 6;
  static const int _maxAbbreviatedMatchesPerQuery = 3;
  static const int _maxTypoQueriesPerFrame = 5;
  static const Set<String> _preferredDisambiguatingClades = {
    'Viridiplantae',
    'Metazoa',
    'Fungi',
    'Bacteria',
    'Archaea',
    'Viruses',
  };
  static const Set<String> _highLevelCladeRanks = {
    'superkingdom',
    'domain',
    'realm',
    'kingdom',
    'phylum',
  };

  final Database db;
  final String dbPath;

  static TaxonomyRepository openFile(String path) {
    final db = sqlite3.open(path);
    return TaxonomyRepository(db, dbPath: path);
  }

  static TaxonomyRepository openReadOnly(String path) {
    final db = sqlite3.open(path, mode: OpenMode.readOnly);
    return TaxonomyRepository(db, dbPath: path);
  }

  static TaxonomyRepository openInMemory() {
    final db = sqlite3.openInMemory();
    return TaxonomyRepository(db);
  }

  void close() => db.close();

  static void createSchema(Database db) {
    db.execute('''
      CREATE TABLE IF NOT EXISTS nodes (
        tax_id INTEGER PRIMARY KEY,
        parent_tax_id INTEGER NOT NULL,
        rank TEXT NOT NULL,
        scientific_name TEXT NOT NULL DEFAULT '',
        child_count INTEGER NOT NULL DEFAULT 0
      );
    ''');

    db.execute('''
      CREATE TABLE IF NOT EXISTS names (
        id INTEGER PRIMARY KEY,
        tax_id INTEGER NOT NULL,
        name_txt TEXT NOT NULL,
        name_class TEXT NOT NULL
      );
    ''');

    db.execute('''
      CREATE VIRTUAL TABLE IF NOT EXISTS names_fts USING fts5(
        name_txt,
        content='names',
        content_rowid='id',
        tokenize='trigram'
      );
    ''');

    db.execute('''
      CREATE TABLE IF NOT EXISTS metadata (
        key TEXT PRIMARY KEY,
        value TEXT NOT NULL
      );
    ''');
  }

  /// Bulk-populates [db] from [nodesLines] and [namesLines] (NCBI .dmp format).
  static ({int nodeCount, int nameCount}) populateFromLines({
    required Database db,
    required Iterable<String> nodesLines,
    required Iterable<String> namesLines,
    bool compactImport = false,
    Map<String, String> metadata = const {},
    void Function(IngestProgress progress)? onProgress,
  }) {
    _beginBulkIngest(db);
    final session = _BulkIngestSession(db, onProgress);

    final ({int nodeCount, int nameCount}) counts;
    try {
      final insertNode = session.prepareNodeInsert();
      try {
        for (final line in nodesLines) {
          session.addNodeLine(insertNode, line);
        }
      } finally {
        insertNode.close();
      }

      final insertName = session.prepareNameInsert();
      try {
        for (final line in namesLines) {
          session.addNameLine(insertName, line);
        }
      } finally {
        insertName.close();
      }

      counts = session.commitWithIndexesAndMetadata(
        compactImport: compactImport,
        metadata: metadata,
      );
    } catch (_) {
      _rollbackIfActive(db);
      rethrow;
    }

    _optimizeAfterPopulate(db, onProgress);
    return counts;
  }

  /// Streams [nodesFile] and [namesFile] into [db] with constant memory usage.
  static Future<({int nodeCount, int nameCount})> populateFromFiles({
    required Database db,
    required File nodesFile,
    required File namesFile,
    bool compactImport = false,
    Map<String, String> metadata = const {},
    void Function(IngestProgress progress)? onProgress,
  }) async {
    _beginBulkIngest(db);
    final session = _BulkIngestSession(db, onProgress);

    final ({int nodeCount, int nameCount}) counts;
    try {
      final insertNode = session.prepareNodeInsert();
      try {
        await for (final line in _readMalformedSafeLines(nodesFile)) {
          session.addNodeLine(insertNode, line);
        }
      } finally {
        insertNode.close();
      }

      final insertName = session.prepareNameInsert();
      try {
        await for (final line in _readMalformedSafeLines(namesFile)) {
          session.addNameLine(insertName, line);
        }
      } finally {
        insertName.close();
      }

      counts = session.commitWithIndexesAndMetadata(
        compactImport: compactImport,
        metadata: metadata,
      );
    } catch (_) {
      _rollbackIfActive(db);
      rethrow;
    }

    _optimizeAfterPopulate(db, onProgress);
    return counts;
  }

  static void _beginBulkIngest(Database db) {
    db.execute('PRAGMA journal_mode = OFF;');
    db.execute('PRAGMA synchronous = OFF;');
    db.execute('PRAGMA temp_store = MEMORY;');
    createSchema(db);
    db.execute('BEGIN TRANSACTION;');
  }

  static void _rollbackIfActive(Database db) {
    if (!db.autocommit) {
      try {
        db.execute('ROLLBACK;');
      } catch (_) {}
    }
  }

  static Stream<String> _readMalformedSafeLines(File file) {
    return file
        .openRead()
        .transform(const Utf8Decoder(allowMalformed: true))
        .transform(const LineSplitter());
  }

  static ({int nodeCount, int nameCount}) _buildIndexesAndMetadata({
    required Database db,
    required int nodeCount,
    required int nameCount,
    required bool compactImport,
    required Map<String, String> metadata,
    void Function(IngestProgress progress)? onProgress,
  }) {
    onProgress?.call(
      const IngestProgress(
        stage: IngestStage.indexing,
        message: 'Building indexes & FTS5 trigram search...',
      ),
    );

    db.execute('''
      CREATE INDEX IF NOT EXISTS idx_nodes_parent ON nodes(parent_tax_id);
      CREATE INDEX IF NOT EXISTS idx_names_tax_id ON names(tax_id);
    ''');

    db.execute('''
      UPDATE nodes
      SET scientific_name = COALESCE(
        (SELECT n.name_txt FROM names n
         WHERE n.tax_id = nodes.tax_id AND n.name_class = 'scientific name'
         LIMIT 1),
        ''
      );
    ''');

    var finalNodeCount = nodeCount;
    var finalNameCount = nameCount;

    if (compactImport) {
      onProgress?.call(
        const IngestProgress(
          stage: IngestStage.indexing,
          message: 'Pruning non-specific leaf taxa (compact mode)...',
        ),
      );
      final matchExpr = nonSpecificSqlMatchExpr('n.scientific_name');
      // Pass 1 full-scans `nodes` once to seed non-specific leaves; Pass 2+
      // only checks distinct parent_tax_id candidates of just-deleted leaves.
      db.execute('''
        DROP TABLE IF EXISTS _prune_ids;
        DROP TABLE IF EXISTS _candidate_ids;
        CREATE TEMP TABLE _prune_ids(
          tax_id INTEGER PRIMARY KEY,
          parent_tax_id INTEGER NOT NULL
        );
        CREATE TEMP TABLE _candidate_ids(
          tax_id INTEGER PRIMARY KEY
        );
      ''');
      try {
        db.execute('''
          INSERT INTO _prune_ids(tax_id, parent_tax_id)
          SELECT n.tax_id, n.parent_tax_id
          FROM nodes n
          WHERE n.tax_id != 1
            AND $matchExpr
            AND NOT EXISTS (
              SELECT 1 FROM nodes ch
              WHERE ch.parent_tax_id = n.tax_id AND ch.tax_id != n.tax_id
            );
        ''');

        while (true) {
          final countRow =
              db.select('SELECT COUNT(*) AS cnt FROM _prune_ids;').first;
          if ((countRow['cnt'] as int) == 0) break;

          db.execute('''
            DELETE FROM _candidate_ids;
            INSERT OR IGNORE INTO _candidate_ids(tax_id)
            SELECT DISTINCT parent_tax_id
            FROM _prune_ids
            WHERE parent_tax_id != 1 AND parent_tax_id != tax_id;
          ''');

          db.execute(
            'DELETE FROM names WHERE tax_id IN (SELECT tax_id FROM _prune_ids);',
          );
          db.execute(
            'DELETE FROM nodes WHERE tax_id IN (SELECT tax_id FROM _prune_ids);',
          );

          db.execute('''
            DELETE FROM _prune_ids;
            INSERT INTO _prune_ids(tax_id, parent_tax_id)
            SELECT n.tax_id, n.parent_tax_id
            FROM _candidate_ids cand
            JOIN nodes n ON n.tax_id = cand.tax_id
            WHERE n.tax_id != 1
              AND $matchExpr
              AND NOT EXISTS (
                SELECT 1 FROM nodes ch
                WHERE ch.parent_tax_id = n.tax_id AND ch.tax_id != n.tax_id
              );
          ''');
        }
      } finally {
        db.execute('''
          DROP TABLE IF EXISTS _prune_ids;
          DROP TABLE IF EXISTS _candidate_ids;
        ''');
      }

      finalNodeCount =
          db.select('SELECT COUNT(*) AS cnt FROM nodes;').first['cnt'] as int;
      finalNameCount =
          db.select('SELECT COUNT(*) AS cnt FROM names;').first['cnt'] as int;
    }

    db.execute(
      'CREATE INDEX IF NOT EXISTS idx_names_txt_nocase ON names(name_txt COLLATE NOCASE);',
    );

    db.execute('''
      UPDATE nodes
      SET child_count = COALESCE(
        (SELECT COUNT(*) FROM nodes c
         WHERE c.parent_tax_id = nodes.tax_id AND c.tax_id != nodes.tax_id),
        0
      );
    ''');

    db.execute("INSERT INTO names_fts(names_fts) VALUES('rebuild');");

    final upsertMeta = db.prepare(
      'INSERT OR REPLACE INTO metadata (key, value) VALUES (?, ?);',
    );
    try {
      final mergedMeta = <String, String>{
        ...metadata,
        'node_count': '$finalNodeCount',
        'name_count': '$finalNameCount',
        'compact_import': '$compactImport',
        'updated_at': DateTime.now().toUtc().toIso8601String(),
      };
      for (final entry in mergedMeta.entries) {
        upsertMeta.execute([entry.key, entry.value]);
      }
    } finally {
      upsertMeta.close();
    }

    return (nodeCount: finalNodeCount, nameCount: finalNameCount);
  }

  static void _optimizeAfterPopulate(
    Database db,
    void Function(IngestProgress progress)? onProgress,
  ) {
    onProgress?.call(
      const IngestProgress(
        stage: IngestStage.finalizing,
        message: 'Optimizing database...',
      ),
    );
    db.execute('ANALYZE;');
    db.execute('PRAGMA journal_mode = DELETE;');
    db.execute('PRAGMA synchronous = NORMAL;');
  }

  DatabaseStatus getStatus() {
    final file = dbPath.isNotEmpty ? File(dbPath) : null;
    final fileExists = file?.existsSync() ?? false;
    int? dbSizeBytes;
    if (file != null && fileExists) {
      try {
        dbSizeBytes = file.lengthSync();
      } catch (_) {
        dbSizeBytes = null;
      }
    }

    try {
      final rows = db.select('SELECT key, value FROM metadata;');
      final map = <String, String>{
        for (final r in rows)
          if (r['key'] is String && r['value'] is String)
            r['key'] as String: r['value'] as String,
      };
      var nodeCount = int.tryParse(map['node_count'] ?? '');
      if (nodeCount == null) {
        final countRows = db.select('SELECT COUNT(*) AS cnt FROM nodes;');
        nodeCount =
            countRows.isNotEmpty ? (countRows.first['cnt'] as int?) ?? 0 : 0;
      }
      return DatabaseStatus(
        exists: dbPath.isEmpty ? true : fileExists,
        dbPath: dbPath,
        nodeCount: nodeCount,
        nameCount: int.tryParse(map['name_count'] ?? '') ?? 0,
        etag: map['etag'],
        lastModified: map['last_modified'],
        updatedAt: DateTime.tryParse(map['updated_at'] ?? ''),
        compactImport: map['compact_import'] == 'true',
        dbSizeBytes: dbSizeBytes,
      );
    } on SqliteException {
      return DatabaseStatus(
        exists: false,
        dbPath: dbPath,
        dbSizeBytes: dbSizeBytes,
      );
    }
  }

  bool _isNodeBelowSpecies(int taxId, String rank) {
    if (taxId == 1) return false;
    if (isInfraspecificRank(rank)) return true;
    final order = taxonomicRankOrder(rank);
    if (order != null) {
      return order > _speciesRankOrder;
    }
    return hasSpeciesAncestor(taxId);
  }

  bool hasSpeciesAncestor(int taxId) {
    final rows = db.select(
      '''
      WITH RECURSIVE anc(tax_id, parent_tax_id, rank, depth) AS (
        SELECT tax_id, parent_tax_id, rank, 0
        FROM nodes
        WHERE tax_id = ?
        UNION ALL
        SELECT p.tax_id, p.parent_tax_id, p.rank, anc.depth + 1
        FROM nodes p
        JOIN anc ON p.tax_id = anc.parent_tax_id
        WHERE p.tax_id != anc.tax_id AND anc.depth < 64
      )
      SELECT 1 FROM anc
      WHERE depth > 0 AND LOWER(rank) = 'species'
      LIMIT 1;
      ''',
      [taxId],
    );
    return rows.isNotEmpty;
  }

  List<TaxonNode> getChildren(
    int parentTaxId, {
    bool hideNonSpecific = false,
    bool hideSubspecies = false,
    int? limit,
    int offset = 0,
  }) {
    if (hideSubspecies) {
      final parent = getNode(parentTaxId);
      if (parent != null) {
        final parentRank = parent.rank.trim().toLowerCase();
        if (parentRank == 'species' ||
            _isNodeBelowSpecies(parentTaxId, parentRank)) {
          return const [];
        }
      }
    }

    final nonSpecificClause =
        hideNonSpecific ? nonSpecificSqlExclusionClause('scientific_name') : '';
    final subspeciesClause =
        hideSubspecies ? infraspecificRankSqlExclusionClause('rank') : '';
    final limitClause = limit != null ? 'LIMIT ? OFFSET ?' : '';
    final params = <Object?>[
      parentTaxId,
      if (limit != null) ...[limit, offset],
    ];
    final rows = db.select(
      '''
      SELECT tax_id, parent_tax_id, rank, scientific_name, child_count
      FROM nodes
      WHERE parent_tax_id = ? AND tax_id != parent_tax_id
        $nonSpecificClause
        $subspeciesClause
      ORDER BY scientific_name COLLATE NOCASE ASC
      $limitClause;
      ''',
      params,
    );
    return rows.map(_rowToNode).toList();
  }

  TaxonNode? getNode(int taxId) {
    final rows = db.select(
      '''
      SELECT tax_id, parent_tax_id, rank, scientific_name, child_count
      FROM nodes
      WHERE tax_id = ?;
      ''',
      [taxId],
    );
    if (rows.isEmpty) return null;
    return _rowToNode(rows.first);
  }

  List<TaxonNode> getLineage(int taxId) {
    final rows = db.select(
      '''
      WITH RECURSIVE anc(tax_id, parent_tax_id, rank, scientific_name, child_count, depth) AS (
        SELECT tax_id, parent_tax_id, rank, scientific_name, child_count, 0
        FROM nodes
        WHERE tax_id = ?
        UNION ALL
        SELECT p.tax_id, p.parent_tax_id, p.rank, p.scientific_name, p.child_count, anc.depth + 1
        FROM nodes p
        JOIN anc ON p.tax_id = anc.parent_tax_id
        WHERE p.tax_id != anc.tax_id AND anc.depth < 64
      )
      SELECT tax_id, parent_tax_id, rank, scientific_name, child_count
      FROM anc
      ORDER BY depth DESC;
      ''',
      [taxId],
    );
    return rows.map(_rowToNode).toList();
  }

  TaxonDetails? getTaxonDetails(
    int taxId, {
    bool hideNonSpecific = false,
    bool hideSubspecies = false,
  }) {
    final node = getNode(taxId);
    if (node == null) return null;

    final nameRows = db.select(
      '''
      SELECT name_txt, name_class
      FROM names
      WHERE tax_id = ?
      ORDER BY
        CASE name_class
          WHEN 'scientific name' THEN 0
          WHEN 'genbank common name' THEN 1
          WHEN 'common name' THEN 2
          ELSE 3
        END,
        name_txt COLLATE NOCASE ASC;
      ''',
      [taxId],
    );

    final names = nameRows
        .map(
          (r) => TaxonName(
            nameTxt: r['name_txt'] as String,
            nameClass: r['name_class'] as String,
          ),
        )
        .toList();

    return TaxonDetails(
      node: node,
      names: names,
      lineage: getLineage(taxId),
      children: getChildren(
        taxId,
        hideNonSpecific: hideNonSpecific,
        hideSubspecies: hideSubspecies,
      ),
    );
  }

  String? getPrimaryCommonName(int taxId) {
    final rows = db.select(
      '''
      SELECT name_txt, name_class
      FROM names
      WHERE tax_id = ?
        AND LOWER(name_class) IN ('genbank common name', 'common name')
      ORDER BY name_txt COLLATE NOCASE ASC;
      ''',
      [taxId],
    );
    String? fallbackCommon;
    for (final r in rows) {
      final nameClass = (r['name_class'] as String).trim().toLowerCase();
      final text = (r['name_txt'] as String).trim();
      if (text.isEmpty) continue;
      if (nameClass == 'genbank common name') {
        return text;
      }
      if (nameClass == 'common name' && fallbackCommon == null) {
        fallbackCommon = text;
      }
    }
    return fallbackCommon;
  }

  List<SearchResult> fuzzySearch(
    String query, {
    NameFilter filter = NameFilter.all,
    bool hideNonSpecific = false,
    bool hideSubspecies = false,
    int limit = 40,
  }) {
    final q = query.trim();
    if (q.isEmpty || limit <= 0) return const [];

    SearchResult? directTaxIdHit;
    final parsedTaxId = _tryParseTaxIdQuery(q);
    if (parsedTaxId != null) {
      final node = getNode(parsedTaxId);
      if (node != null) {
        directTaxIdHit = SearchResult(
          taxId: node.taxId,
          matchedName: node.scientificName.isNotEmpty
              ? node.scientificName
              : 'TaxID $parsedTaxId',
          nameClass: 'scientific name',
          scientificName: node.scientificName,
          rank: node.rank,
          score: 2.0,
        );
      }
    }

    final classClause = _filterClause(filter);
    final nonSpecificClause = hideNonSpecific
        ? nonSpecificSqlExclusionClause('nd.scientific_name')
        : '';
    final subspeciesClause = hideSubspecies
        ? '''
          ${infraspecificRankSqlExclusionClause('nd.rank')}
          AND NOT EXISTS (
            SELECT 1 FROM nodes p
            WHERE p.tax_id = nd.parent_tax_id
              AND p.tax_id != nd.tax_id
              AND LOWER(p.rank) = 'species'
          )
          AND NOT (
            LOWER(nd.rank) IN ('no rank', 'clade')
            AND EXISTS (
              WITH RECURSIVE anc(tax_id, parent_tax_id, rank, depth) AS (
                SELECT p0.tax_id, p0.parent_tax_id, p0.rank, 1
                FROM nodes p0
                WHERE p0.tax_id = nd.parent_tax_id
                  AND p0.tax_id != nd.tax_id
                UNION ALL
                SELECT p.tax_id, p.parent_tax_id, p.rank, anc.depth + 1
                FROM nodes p
                JOIN anc ON p.tax_id = anc.parent_tax_id
                WHERE p.tax_id != anc.tax_id
                  AND anc.depth < 16
              )
              SELECT 1 FROM anc
              WHERE LOWER(rank) = 'species'
              LIMIT 1
            )
          )
        '''
        : '';
    final candidates = <int, _CandidateRow>{};

    // Stage 1A: Fast B-tree index range prefix match on idx_names_txt_nocase.
    // Using >= / < COLLATE NOCASE (instead of LIKE ... ESCAPE) guarantees
    // O(log N) index lookup instead of a 4M-row full table scan.
    final bounds = _prefixRangeBounds(q);
    if (bounds != null) {
      const prefixLimit = 250;
      final prefixRows = db.select(
        '''
        SELECT n.id, n.tax_id, n.name_txt, n.name_class, nd.scientific_name, nd.rank
        FROM names n
        JOIN nodes nd ON nd.tax_id = n.tax_id
        WHERE n.name_txt >= ? COLLATE NOCASE
          AND n.name_txt < ? COLLATE NOCASE
          $classClause
          $nonSpecificClause
          $subspeciesClause
        LIMIT $prefixLimit;
        ''',
        [bounds.lower, bounds.upper],
      );
      for (final r in prefixRows) {
        final id = r['id'] as int;
        candidates[id] = _CandidateRow.fromSql(r);
      }

      // Also check bracketed genus prefixes (e.g. "[Candida] glabrata") so
      // NCBI square-bracketed species are never skipped when Stage 1A fills.
      if (!q.contains(' ') && filter != NameFilter.common) {
        final bracketBounds = _prefixRangeBounds('[$q');
        if (bracketBounds != null) {
          final bracketRows = db.select(
            '''
            SELECT n.id, n.tax_id, n.name_txt, n.name_class, nd.scientific_name, nd.rank
            FROM names n
            JOIN nodes nd ON nd.tax_id = n.tax_id
            WHERE n.name_txt >= ? COLLATE NOCASE
              AND n.name_txt < ? COLLATE NOCASE
              $classClause
              $nonSpecificClause
              $subspeciesClause
            LIMIT 40;
            ''',
            [bracketBounds.lower, bracketBounds.upper],
          );
          for (final r in bracketRows) {
            final id = r['id'] as int;
            candidates.putIfAbsent(id, () => _CandidateRow.fromSql(r));
          }
        }
      }

      // In COLLATE NOCASE B-tree order, ASCII space (' ', 32) sorts before
      // letters ('a'..'z', 97..122). When a genus has hundreds of "<Genus> <sp>"
      // rows, the first LIMIT cap can fill entirely with species/strains before
      // reaching suprageneric continuations like "<Genus>ales" or "<Genus>iaceae".
      // 1) For single-word queries, jump directly to letter continuations
      //    [q + 'a', q + '{') in O(log N), skipping all "<q> ..." rows, and
      //    also fetch direct binomial species starting with "<q> " so strains
      //    or complexes cannot crowd out species when hideSubspecies is off.
      if (prefixRows.length >= prefixLimit && !q.contains(' ')) {
        final lowerQ = q.toLowerCase();
        final letterContRows = db.select(
          '''
          SELECT n.id, n.tax_id, n.name_txt, n.name_class, nd.scientific_name, nd.rank
          FROM names n
          JOIN nodes nd ON nd.tax_id = n.tax_id
          WHERE n.name_txt >= ? COLLATE NOCASE
            AND n.name_txt < ? COLLATE NOCASE
            $classClause
            $nonSpecificClause
            $subspeciesClause
          LIMIT 120;
          ''',
          ['${lowerQ}a', '$lowerQ{'],
        );
        for (final r in letterContRows) {
          final id = r['id'] as int;
          candidates.putIfAbsent(id, () => _CandidateRow.fromSql(r));
        }

        if (filter != NameFilter.common) {
          final speciesGenusRows = db.select(
            '''
            SELECT n.id, n.tax_id, n.name_txt, n.name_class, nd.scientific_name, nd.rank
            FROM names n
            JOIN nodes nd ON nd.tax_id = n.tax_id
            WHERE n.name_txt >= ? COLLATE NOCASE
              AND n.name_txt < ? COLLATE NOCASE
              AND LOWER(nd.rank) = 'species'
              AND n.name_class = 'scientific name'
              $nonSpecificClause
            LIMIT 80;
            ''',
            ['$lowerQ ', '$lowerQ!'],
          );
          for (final r in speciesGenusRows) {
            final id = r['id'] as int;
            candidates.putIfAbsent(id, () => _CandidateRow.fromSql(r));
          }
        }
      }

      // 2) For capped prefixes of 3+ chars (e.g. "enterobact" -> hundreds of
      //    "Enterobacter <sp>" rows before "Enterobacterales"/"Enterobacteriaceae"),
      //    also fetch suprageneric and genus-level prefix matches directly so
      //    higher-ranked clades are never truncated out before scoring.
      if (prefixRows.length >= prefixLimit && q.length >= 3) {
        final supragenericClause = supragenericRankSqlInclusionClause('nd.rank');
        final supragenericRows = db.select(
          '''
          SELECT n.id, n.tax_id, n.name_txt, n.name_class, nd.scientific_name, nd.rank
          FROM names n
          JOIN nodes nd ON nd.tax_id = n.tax_id
          WHERE n.name_txt >= ? COLLATE NOCASE
            AND n.name_txt < ? COLLATE NOCASE
            $supragenericClause
            $classClause
            $nonSpecificClause
            $subspeciesClause
          LIMIT 80;
          ''',
          [bounds.lower, bounds.upper],
        );
        for (final r in supragenericRows) {
          final id = r['id'] as int;
          candidates.putIfAbsent(id, () => _CandidateRow.fromSql(r));
        }

        final genusClause = genusRankSqlInclusionClause('nd.rank');
        final genusRows = db.select(
          '''
          SELECT n.id, n.tax_id, n.name_txt, n.name_class, nd.scientific_name, nd.rank
          FROM names n
          JOIN nodes nd ON nd.tax_id = n.tax_id
          WHERE n.name_txt >= ? COLLATE NOCASE
            AND n.name_txt < ? COLLATE NOCASE
            $genusClause
            $classClause
            $nonSpecificClause
          LIMIT 80;
          ''',
          [bounds.lower, bounds.upper],
        );
        for (final r in genusRows) {
          final id = r['id'] as int;
          candidates.putIfAbsent(id, () => _CandidateRow.fromSql(r));
        }
      }
    }

    // Stage 1B-0: For single-word queries of 3+ chars, always check exact
    // species-epithet matches (e.g. "coli" -> "Escherichia coli", "sapiens" ->
    // "Homo sapiens") and multi-word primary common names (e.g. "cat" ->
    // "domestic cat", "bear" -> "polar bear") via FTS5 trigram even when
    // prefix hits already filled `limit`.
    if (q.length >= 3 && !q.contains(' ')) {
      final escaped = q.replaceAll('"', '""');
      final lowerQ = q.toLowerCase();
      final escapedLike = lowerQ
          .replaceAll(r'\', r'\\')
          .replaceAll('%', r'\%')
          .replaceAll('_', r'\_');

      if (filter != NameFilter.common) {
        final epithetRows = db.select(
          '''
          SELECT n.id, n.tax_id, n.name_txt, n.name_class, nd.scientific_name, nd.rank
          FROM names_fts f
          JOIN names n ON n.id = f.rowid
          JOIN nodes nd ON nd.tax_id = n.tax_id
          WHERE names_fts MATCH ?
            AND LOWER(nd.rank) = 'species'
            AND n.name_class = 'scientific name'
            AND LOWER(n.name_txt) LIKE ? ESCAPE '\\'
            $nonSpecificClause
          LIMIT 80;
          ''',
          ['" $escaped"', '% $escapedLike'],
        );
        for (final r in epithetRows) {
          final id = r['id'] as int;
          candidates.putIfAbsent(id, () => _CandidateRow.fromSql(r));
        }
      }

      if (filter != NameFilter.scientific) {
        final exactCommonRows = db.select(
          '''
          SELECT n.id, n.tax_id, n.name_txt, n.name_class, nd.scientific_name, nd.rank
          FROM names_fts f
          JOIN names n ON n.id = f.rowid
          JOIN nodes nd ON nd.tax_id = n.tax_id
          WHERE names_fts MATCH ?
            AND LOWER(n.name_class) IN ('genbank common name', 'common name', 'blast name')
            AND LOWER(n.name_txt) LIKE ? ESCAPE '\\'
            $nonSpecificClause
            $subspeciesClause
          LIMIT 80;
          ''',
          ['" $escaped"', '% $escapedLike'],
        );
        for (final r in exactCommonRows) {
          final id = r['id'] as int;
          candidates.putIfAbsent(id, () => _CandidateRow.fromSql(r));
        }

        if (exactCommonRows.length < 80) {
          final remaining = 80 - exactCommonRows.length;
          final wordCommonRows = db.select(
            '''
            SELECT n.id, n.tax_id, n.name_txt, n.name_class, nd.scientific_name, nd.rank
            FROM names_fts f
            JOIN names n ON n.id = f.rowid
            JOIN nodes nd ON nd.tax_id = n.tax_id
            WHERE names_fts MATCH ?
              AND LOWER(n.name_class) IN ('genbank common name', 'common name', 'blast name')
              $nonSpecificClause
              $subspeciesClause
            LIMIT $remaining;
            ''',
            ['" $escaped"'],
          );
          for (final r in wordCommonRows) {
            final id = r['id'] as int;
            candidates.putIfAbsent(id, () => _CandidateRow.fromSql(r));
          }
        }
      }
    }

    // Stage 1B: Fast FTS5 trigram exact-substring phrase match (intersects
    // trigram posting lists; no ORDER BY bm25 full-corpus sort).
    if (q.length >= 3 && candidates.length < limit) {
      final phraseExpr = '"${q.replaceAll('"', '""')}"';
      final phraseRows = db.select(
        '''
        SELECT n.id, n.tax_id, n.name_txt, n.name_class, nd.scientific_name, nd.rank
        FROM names_fts f
        JOIN names n ON n.id = f.rowid
        JOIN nodes nd ON nd.tax_id = n.tax_id
        WHERE names_fts MATCH ?
          $classClause
          $nonSpecificClause
          $subspeciesClause
        LIMIT 200;
        ''',
        [phraseExpr],
      );
      for (final r in phraseRows) {
        final id = r['id'] as int;
        candidates.putIfAbsent(id, () => _CandidateRow.fromSql(r));
      }
    }

    // Stage 1C: Selective typo-tolerant fallback ONLY when prefix + phrase
    // matches found very few candidates. Uses per-word trigram groups (AND
    // first for multi-word queries, falling back to OR if < 10 matched).
    if (parsedTaxId == null && q.length >= 4 && candidates.length < 15) {
      final wordGroups = _buildSelectiveTypoWordGroups(q);
      if (wordGroups.length >= 2) {
        final cappedGroups = wordGroups.take(3).toList();
        final andExpr = cappedGroups.join(' AND ');
        final andRows = db.select(
          '''
          SELECT n.id, n.tax_id, n.name_txt, n.name_class, nd.scientific_name, nd.rank
          FROM names_fts f
          JOIN names n ON n.id = f.rowid
          JOIN nodes nd ON nd.tax_id = n.tax_id
          WHERE names_fts MATCH ?
            $classClause
            $nonSpecificClause
            $subspeciesClause
          LIMIT 200;
          ''',
          [andExpr],
        );
        for (final r in andRows) {
          final id = r['id'] as int;
          candidates.putIfAbsent(id, () => _CandidateRow.fromSql(r));
        }

        if (andRows.length < 10) {
          final orExpr = cappedGroups.join(' OR ');
          final orRows = db.select(
            '''
            SELECT n.id, n.tax_id, n.name_txt, n.name_class, nd.scientific_name, nd.rank
            FROM names_fts f
            JOIN names n ON n.id = f.rowid
            JOIN nodes nd ON nd.tax_id = n.tax_id
            WHERE names_fts MATCH ?
              $classClause
              $nonSpecificClause
              $subspeciesClause
            LIMIT 300;
            ''',
            [orExpr],
          );
          for (final r in orRows) {
            final id = r['id'] as int;
            candidates.putIfAbsent(id, () => _CandidateRow.fromSql(r));
          }
        }
      } else if (wordGroups.length == 1) {
        final typoRows = db.select(
          '''
          SELECT n.id, n.tax_id, n.name_txt, n.name_class, nd.scientific_name, nd.rank
          FROM names_fts f
          JOIN names n ON n.id = f.rowid
          JOIN nodes nd ON nd.tax_id = n.tax_id
          WHERE names_fts MATCH ?
            $classClause
            $nonSpecificClause
            $subspeciesClause
          LIMIT 300;
          ''',
          [wordGroups.first],
        );
        for (final r in typoRows) {
          final id = r['id'] as int;
          candidates.putIfAbsent(id, () => _CandidateRow.fromSql(r));
        }
      }
    }

    // Stage 2: Fuzzy re-rank & deduplicate by tax_id.
    final belowSpeciesCache = <int, bool>{};
    final bestByTaxId = <int, SearchResult>{};
    if (directTaxIdHit != null) {
      bestByTaxId[directTaxIdHit.taxId] = directTaxIdHit;
    }
    for (final c in candidates.values) {
      if (hideSubspecies) {
        final below = belowSpeciesCache.putIfAbsent(
          c.taxId,
          () => _isNodeBelowSpecies(c.taxId, c.rank),
        );
        if (below) continue;
      }
      final score = scoreFuzzyMatch(
        query: q,
        candidateName: c.nameTxt,
        nameClass: c.nameClass,
        rank: c.rank,
      );
      final existing = bestByTaxId[c.taxId];
      if (existing == null || score > existing.score) {
        bestByTaxId[c.taxId] = SearchResult(
          taxId: c.taxId,
          matchedName: c.nameTxt,
          nameClass: c.nameClass,
          scientificName: c.scientificName,
          rank: c.rank,
          score: score,
        );
      }
    }

    final rankSortKeyCache = <int, (int rankOrder, int depth)>{};
    (int, int) rankSortKey(SearchResult result) {
      return rankSortKeyCache.putIfAbsent(result.taxId, () {
        if (result.taxId == 1) return (0, 0);
        final explicitOrder = taxonomicRankOrder(result.rank);
        if (explicitOrder != null) {
          return (explicitOrder, 0);
        }
        // For unranked nodes (`clade`, `no rank`, etc.), infer effective rank
        // just below the nearest ranked ancestor and preserve lineage depth
        // so shallower clades sort ahead of deeper nested clades.
        final lineage = getLineage(result.taxId);
        final depth = lineage.isEmpty ? 0 : lineage.length - 1;
        for (int i = lineage.length - 2; i >= 0; i--) {
          final ancestor = lineage[i];
          if (ancestor.taxId == 1) {
            return (5, depth);
          }
          final ancestorOrder = taxonomicRankOrder(ancestor.rank);
          if (ancestorOrder != null) {
            return (ancestorOrder + 5, depth);
          }
        }
        return (999, depth);
      });
    }

    final sorted = bestByTaxId.values.toList()
      ..sort((a, b) {
        final scoreDiff = b.score - a.score;
        if (scoreDiff.abs() > 1e-9) {
          return scoreDiff > 0 ? 1 : -1;
        }
        final (aRank, aDepth) = rankSortKey(a);
        final (bRank, bDepth) = rankSortKey(b);
        final rankCmp = aRank.compareTo(bRank);
        if (rankCmp != 0) return rankCmp;
        final depthCmp = aDepth.compareTo(bDepth);
        if (depthCmp != 0) return depthCmp;
        final nameCmp = a.scientificName
            .toLowerCase()
            .compareTo(b.scientificName.toLowerCase());
        if (nameCmp != 0) return nameCmp;
        return a.taxId.compareTo(b.taxId);
      });

    if (sorted.length > limit) {
      return sorted.sublist(0, limit);
    }
    return sorted;
  }

  /// Resolves a frame's extracted OCR Latin-name candidates in four passes:
  /// exact B-tree batch lookup, abbreviated binomial expansion, strict
  /// Damerau-Levenshtein typo fallback, and homonym clade disambiguation.
  List<ScannedTaxonMatch> resolveScannedCandidates(
    List<ScanLookupQuery> queries, {
    bool hideNonSpecific = true,
    bool hideSubspecies = true,
  }) {
    if (queries.isEmpty) return const [];

    final dedupedQueries = <ScanLookupQuery>[];
    final seenQueryKeys = <(String, ScanCandidateKind)>{};
    for (final q in queries) {
      if (seenQueryKeys.add((q.candidateKey, q.kind))) {
        dedupedQueries.add(q);
      }
    }
    if (dedupedQueries.isEmpty) return const [];

    final nonSpecificClause = hideNonSpecific
        ? nonSpecificSqlExclusionClause('nd.scientific_name')
        : '';
    final subspeciesSqlClause = hideSubspecies
        ? infraspecificRankSqlExclusionClause('nd.rank')
        : '';
    final belowSpeciesCache = <int, bool>{};
    bool isHiddenSubspecies(int taxId, String rank) {
      if (!hideSubspecies) return false;
      return belowSpeciesCache.putIfAbsent(
        taxId,
        () => _isNodeBelowSpecies(taxId, rank),
      );
    }

    final hitsByQuery = <(String, ScanCandidateKind), List<_ScanCandidateHit>>{};

    // Pass 1: Exact batched B-tree lookup via idx_names_txt_nocase.
    _resolveExactScanBatch(
      dedupedQueries: dedupedQueries,
      nonSpecificClause: nonSpecificClause,
      subspeciesSqlClause: subspeciesSqlClause,
      isHiddenSubspecies: isHiddenSubspecies,
      hitsByQuery: hitsByQuery,
    );

    // Pass 2: Abbreviated binomial lookup (e.g. "E. coli"), capped at 6/frame.
    var abbreviatedCount = 0;
    for (final query in dedupedQueries) {
      if (query.kind != ScanCandidateKind.abbreviatedBinomial) continue;
      if (abbreviatedCount >= _maxAbbreviatedQueriesPerFrame) break;
      final parsed = _parseAbbreviatedBinomial(query.text);
      if (parsed == null) continue;
      abbreviatedCount++;

      final hits = _resolveAbbreviatedScanBinomial(
        initial: parsed.initial,
        epithet: parsed.epithet,
        nonSpecificClause: nonSpecificClause,
        isHiddenSubspecies: isHiddenSubspecies,
      );
      if (hits.isNotEmpty) {
        hitsByQuery[(query.candidateKey, query.kind)] = hits;
      }
    }

    // Pass 3: Strict italic-OCR typo fallback for unmatched 2-word binomials.
    var typoCount = 0;
    for (final query in dedupedQueries) {
      if (query.kind != ScanCandidateKind.binomial) continue;
      final queryKey = (query.candidateKey, query.kind);
      if (hitsByQuery[queryKey]?.isNotEmpty ?? false) continue;
      if (typoCount >= _maxTypoQueriesPerFrame) break;

      final normalized = _normalizeSpaces(query.text);
      final words = normalized.split(' ');
      if (words.length != 2 ||
          words[0].length < 4 ||
          words[1].length < 4 ||
          normalized.length < 9) {
        continue;
      }
      final wordGroups = _buildSelectiveTypoWordGroups(normalized);
      if (wordGroups.length != 2) continue;
      typoCount++;

      final typoHit = _resolveTypoScanBinomial(
        normalizedQuery: normalized,
        wordGroups: wordGroups,
        nonSpecificClause: nonSpecificClause,
        subspeciesSqlClause: subspeciesSqlClause,
        isHiddenSubspecies: isHiddenSubspecies,
      );
      if (typoHit != null) {
        hitsByQuery[queryKey] = [typoHit];
      }
    }

    // Assemble deduplicated matches per (candidateKey, taxId) in query order.
    final dedupedMatches = <(String, int), ScannedTaxonMatch>{};
    for (final query in dedupedQueries) {
      final hits = hitsByQuery[(query.candidateKey, query.kind)];
      if (hits == null || hits.isEmpty) continue;
      for (final hit in hits) {
        final match = ScannedTaxonMatch(
          candidateKey: query.candidateKey,
          taxId: hit.taxId,
          matchedName: hit.matchedName,
          nameClass: hit.nameClass,
          scientificName: hit.scientificName,
          rank: hit.rank,
          parentName: hit.parentName,
          isFuzzyMatch: hit.isFuzzyMatch,
        );
        final key = (query.candidateKey, hit.taxId);
        final existing = dedupedMatches[key];
        if (existing == null || _shouldReplaceMatch(existing, match)) {
          dedupedMatches[key] = match;
        }
      }
    }

    if (dedupedMatches.isEmpty) return const [];

    // Pass 4: Homonym clade disambiguation.
    return _disambiguateScanHomonyms(dedupedMatches.values.toList());
  }

  void _resolveExactScanBatch({
    required List<ScanLookupQuery> dedupedQueries,
    required String nonSpecificClause,
    required String subspeciesSqlClause,
    required bool Function(int taxId, String rank) isHiddenSubspecies,
    required Map<(String, ScanCandidateKind), List<_ScanCandidateHit>>
        hitsByQuery,
  }) {
    final lookupBindingsByLower = <String, String>{};
    final queriesByLookupLower = <String, List<ScanLookupQuery>>{};

    void registerLookup(String term, ScanLookupQuery query) {
      final lower = term.toLowerCase();
      lookupBindingsByLower.putIfAbsent(lower, () => term);
      final bucket = queriesByLookupLower.putIfAbsent(lower, () => []);
      if (!bucket.contains(query)) {
        bucket.add(query);
      }
    }

    for (final query in dedupedQueries) {
      if (query.kind == ScanCandidateKind.abbreviatedBinomial) continue;
      final normalized = _normalizeSpaces(query.text);
      if (normalized.isEmpty) continue;
      registerLookup(normalized, query);

      final words = normalized.split(' ');
      if (words.length >= 2 && !normalized.startsWith('[')) {
        final bracketed = '[${words.first}] ${words.sublist(1).join(' ')}';
        registerLookup(bracketed, query);
      }
    }

    if (lookupBindingsByLower.isEmpty) return;

    final lookupTerms = lookupBindingsByLower.values.toList(growable: false);
    final perQueryHits =
        <(String, ScanCandidateKind), Map<int, _ScanCandidateHit>>{};

    for (var offset = 0;
        offset < lookupTerms.length;
        offset += _scanExactBatchSize) {
      final end = math.min(offset + _scanExactBatchSize, lookupTerms.length);
      final chunk = lookupTerms.sublist(offset, end);
      final placeholders = List<String>.filled(chunk.length, '?').join(', ');

      final rows = db.select(
        '''
        SELECT n.name_txt, n.name_class, nd.tax_id, nd.parent_tax_id,
               nd.scientific_name, nd.rank, p.scientific_name AS parent_name
        FROM names n
        JOIN nodes nd ON nd.tax_id = n.tax_id
        LEFT JOIN nodes p ON p.tax_id = nd.parent_tax_id
        WHERE n.name_txt COLLATE NOCASE IN ($placeholders)
          AND n.name_class IN ('scientific name', 'synonym', 'equivalent name')
          $nonSpecificClause
          $subspeciesSqlClause;
        ''',
        chunk,
      );

      for (final r in rows) {
        final taxId = r['tax_id'] as int;
        final rank = r['rank'] as String;
        if (isHiddenSubspecies(taxId, rank)) continue;

        final nameTxt = r['name_txt'] as String;
        final normRowLower = _normalizeSpaces(nameTxt).toLowerCase();
        final matchedQueries = <ScanLookupQuery>{
          ...?queriesByLookupLower[normRowLower],
        };
        if (normRowLower.contains('[') || normRowLower.contains(']')) {
          final debracketed = _normalizeSpaces(
            normRowLower.replaceAll(_squareBracketsPattern, ''),
          );
          final fallback = queriesByLookupLower[debracketed];
          if (fallback != null) {
            matchedQueries.addAll(fallback);
          }
        }
        if (matchedQueries.isEmpty) continue;

        final scientificName = r['scientific_name'] as String;
        final hit = _ScanCandidateHit.fromSql(r);

        for (final query in matchedQueries) {
          if (query.kind == ScanCandidateKind.uninomial) {
            final rankLower = rank.trim().toLowerCase();
            if (rankLower == 'species' ||
                isInfraspecificRank(rank) ||
                scientificName.contains(' ')) {
              continue;
            }
          }

          final bucket = perQueryHits.putIfAbsent(
            (query.candidateKey, query.kind),
            () => <int, _ScanCandidateHit>{},
          );
          final existing = bucket[taxId];
          if (existing == null ||
              _scanNameClassPriority(hit.nameClass) >
                  _scanNameClassPriority(existing.nameClass)) {
            bucket[taxId] = hit;
          }
        }
      }
    }

    for (final entry in perQueryHits.entries) {
      final list = entry.value.values.toList()
        ..sort((a, b) {
          final clsCmp = _scanNameClassPriority(b.nameClass)
              .compareTo(_scanNameClassPriority(a.nameClass));
          if (clsCmp != 0) return clsCmp;
          final rankCmp = (taxonomicRankOrder(a.rank) ?? 999)
              .compareTo(taxonomicRankOrder(b.rank) ?? 999);
          if (rankCmp != 0) return rankCmp;
          return a.taxId.compareTo(b.taxId);
        });
      hitsByQuery[entry.key] = list;
    }
  }

  List<_ScanCandidateHit> _resolveAbbreviatedScanBinomial({
    required String initial,
    required String epithet,
    required String nonSpecificClause,
    required bool Function(int taxId, String rank) isHiddenSubspecies,
  }) {
    final bounds = _prefixRangeBounds(initial);
    if (bounds == null) return const [];

    final escapedFtsEpithet = epithet.replaceAll('"', '""');
    final escapedLikeEpithet = _escapeSqlLike(epithet);

    final rows = db.select(
      '''
      SELECT n.name_txt, n.name_class, nd.tax_id, nd.parent_tax_id,
             nd.scientific_name, nd.rank, p.scientific_name AS parent_name
      FROM names_fts f
      JOIN names n ON n.id = f.rowid
      JOIN nodes nd ON nd.tax_id = n.tax_id
      LEFT JOIN nodes p ON p.tax_id = nd.parent_tax_id
      WHERE names_fts MATCH ?
        AND n.name_txt >= ? COLLATE NOCASE
        AND n.name_txt < ? COLLATE NOCASE
        AND LOWER(nd.rank) = 'species'
        AND n.name_class = 'scientific name'
        AND LOWER(n.name_txt) LIKE ? ESCAPE '\\'
        $nonSpecificClause
      LIMIT 16;
      ''',
      [
        '" $escapedFtsEpithet"',
        bounds.lower,
        bounds.upper,
        '% $escapedLikeEpithet',
      ],
    );

    final byTaxId = <int, _ScanCandidateHit>{};
    for (final r in rows) {
      final taxId = r['tax_id'] as int;
      final rank = r['rank'] as String;
      if (isHiddenSubspecies(taxId, rank)) continue;

      final nameTxt = r['name_txt'] as String;
      final words = _normalizeSpaces(nameTxt).split(' ');
      if (words.length != 2) continue;
      if (!words[0].toLowerCase().startsWith(initial)) continue;
      if (words[1].toLowerCase() != epithet) continue;

      byTaxId.putIfAbsent(taxId, () => _ScanCandidateHit.fromSql(r));
    }
    if (byTaxId.isEmpty) return const [];

    final sorted = byTaxId.values.toList()
      ..sort((a, b) {
        final aGenus = _normalizeSpaces(a.matchedName).split(' ').first;
        final bGenus = _normalizeSpaces(b.matchedName).split(' ').first;
        final aCanonical = _asciiLettersOnlyPattern.hasMatch(aGenus);
        final bCanonical = _asciiLettersOnlyPattern.hasMatch(bGenus);
        if (aCanonical != bCanonical) {
          return aCanonical ? -1 : 1;
        }
        final lenCmp = aGenus.length.compareTo(bGenus.length);
        if (lenCmp != 0) return lenCmp;
        final nameCmp =
            a.scientificName.toLowerCase().compareTo(b.scientificName.toLowerCase());
        if (nameCmp != 0) return nameCmp;
        return a.taxId.compareTo(b.taxId);
      });

    if (sorted.length > _maxAbbreviatedMatchesPerQuery) {
      return sorted.sublist(0, _maxAbbreviatedMatchesPerQuery);
    }
    return sorted;
  }

  _ScanCandidateHit? _resolveTypoScanBinomial({
    required String normalizedQuery,
    required List<String> wordGroups,
    required String nonSpecificClause,
    required String subspeciesSqlClause,
    required bool Function(int taxId, String rank) isHiddenSubspecies,
  }) {
    final queryLower = normalizedQuery.toLowerCase();
    final maxEdits = queryLower.length >= 13 ? 2 : 1;
    final matchExpr = '${wordGroups[0]} AND ${wordGroups[1]}';

    final rows = db.select(
      '''
      SELECT n.name_txt, n.name_class, nd.tax_id, nd.parent_tax_id,
             nd.scientific_name, nd.rank, p.scientific_name AS parent_name
      FROM names_fts f
      JOIN names n ON n.id = f.rowid
      JOIN nodes nd ON nd.tax_id = n.tax_id
      LEFT JOIN nodes p ON p.tax_id = nd.parent_tax_id
      WHERE names_fts MATCH ?
        AND n.name_class IN ('scientific name', 'synonym')
        $nonSpecificClause
        $subspeciesSqlClause
      LIMIT 60;
      ''',
      [matchExpr],
    );

    _ScanCandidateHit? bestHit;
    var bestDist = maxEdits + 1;

    for (final r in rows) {
      final taxId = r['tax_id'] as int;
      final rank = r['rank'] as String;
      if (isHiddenSubspecies(taxId, rank)) continue;

      final nameTxt = r['name_txt'] as String;
      final candidateLower = _normalizeSpaces(nameTxt).toLowerCase();
      if (candidateLower.isEmpty ||
          candidateLower.codeUnitAt(0) != queryLower.codeUnitAt(0)) {
        continue;
      }

      final dist = damerauLevenshtein(queryLower, candidateLower);
      if (dist > maxEdits) continue;

      final candidate = _ScanCandidateHit.fromSql(r, isFuzzyMatch: true);
      if (bestHit == null ||
          _isBetterTypoHit(
            candidate: candidate,
            candidateDist: dist,
            currentBest: bestHit,
            currentBestDist: bestDist,
          )) {
        bestHit = candidate;
        bestDist = dist;
      }
    }

    return bestHit;
  }

  List<ScannedTaxonMatch> _disambiguateScanHomonyms(
    List<ScannedTaxonMatch> matches,
  ) {
    final taxIdsByCandidateKey = <String, Set<int>>{};
    final taxIdsBySciName = <String, Set<int>>{};

    for (final m in matches) {
      taxIdsByCandidateKey
          .putIfAbsent(m.candidateKey, () => <int>{})
          .add(m.taxId);
      taxIdsBySciName
          .putIfAbsent(m.scientificName.toLowerCase(), () => <int>{})
          .add(m.taxId);
    }

    bool needsDisambiguation(ScannedTaxonMatch m) {
      return (taxIdsByCandidateKey[m.candidateKey]?.length ?? 0) > 1 ||
          (taxIdsBySciName[m.scientificName.toLowerCase()]?.length ?? 0) > 1;
    }

    final collidingTaxIds = <int>{};
    for (final m in matches) {
      if (needsDisambiguation(m)) {
        collidingTaxIds.add(m.taxId);
      }
    }
    if (collidingTaxIds.isEmpty) {
      return matches;
    }

    final lineageCache = <int, List<TaxonNode>>{};
    final cladeByTaxId = <int, String?>{};
    for (final taxId in collidingTaxIds) {
      final lineage = lineageCache.putIfAbsent(taxId, () => getLineage(taxId));
      cladeByTaxId[taxId] = _pickHighLevelCladeLabel(taxId, lineage);
    }

    // Refine any collision group whose distinct taxa still received the same
    // clade label (e.g. two animal genera both initially labeled "Metazoa").
    void refineCollidingGroup(Set<int> groupTaxIds) {
      if (groupTaxIds.length <= 1) return;
      final byLabel = <String, List<int>>{};
      for (final taxId in groupTaxIds) {
        final label = cladeByTaxId[taxId];
        if (label == null) continue;
        byLabel.putIfAbsent(label, () => []).add(taxId);
      }
      for (final tied in byLabel.values) {
        if (tied.length <= 1) continue;
        final refined = _refineCollidingCladeLabels(tied, lineageCache);
        for (final entry in refined.entries) {
          cladeByTaxId[entry.key] = entry.value;
        }
      }
    }

    for (final group in taxIdsByCandidateKey.values) {
      refineCollidingGroup(group);
    }
    for (final group in taxIdsBySciName.values) {
      refineCollidingGroup(group);
    }

    return matches
        .map((m) {
          if (!needsDisambiguation(m)) return m;
          final clade = cladeByTaxId[m.taxId];
          if (clade == null || clade.isEmpty) return m;
          return m.copyWith(disambiguatingClade: clade);
        })
        .toList(growable: false);
  }

  static String? _pickHighLevelCladeLabel(int taxId, List<TaxonNode> lineage) {
    if (lineage.isEmpty) return null;

    bool isRootOrCellular(TaxonNode node) {
      if (node.taxId == 1) return true;
      return node.scientificName.trim().toLowerCase() == 'cellular organisms';
    }

    String? findMatch({
      required bool strictAncestorsOnly,
      required bool Function(TaxonNode node) predicate,
    }) {
      for (final node in lineage) {
        if (strictAncestorsOnly && node.taxId == taxId) continue;
        if (isRootOrCellular(node)) continue;
        if (node.scientificName.trim().isEmpty) continue;
        if (predicate(node)) {
          return node.scientificName;
        }
      }
      return null;
    }

    return findMatch(
          strictAncestorsOnly: true,
          predicate: (n) =>
              _preferredDisambiguatingClades.contains(n.scientificName),
        ) ??
        findMatch(
          strictAncestorsOnly: false,
          predicate: (n) =>
              _preferredDisambiguatingClades.contains(n.scientificName),
        ) ??
        findMatch(
          strictAncestorsOnly: true,
          predicate: (n) =>
              _highLevelCladeRanks.contains(n.rank.trim().toLowerCase()),
        ) ??
        findMatch(
          strictAncestorsOnly: false,
          predicate: (n) =>
              _highLevelCladeRanks.contains(n.rank.trim().toLowerCase()),
        ) ??
        findMatch(strictAncestorsOnly: true, predicate: (_) => true) ??
        findMatch(strictAncestorsOnly: false, predicate: (_) => true);
  }

  static Map<int, String> _refineCollidingCladeLabels(
    List<int> taxIds,
    Map<int, List<TaxonNode>> lineageCache,
  ) {
    final lineages = <int, List<TaxonNode>>{
      for (final id in taxIds)
        if ((lineageCache[id] ?? const []).isNotEmpty) id: lineageCache[id]!,
    };
    if (lineages.length < 2) return const {};

    final minLen = lineages.values
        .map((l) => l.length)
        .reduce((a, b) => math.min(a, b));
    var commonPrefix = 0;
    while (commonPrefix < minLen) {
      final firstId = lineages.values.first[commonPrefix].taxId;
      final allSame =
          lineages.values.every((l) => l[commonPrefix].taxId == firstId);
      if (!allSame) break;
      commonPrefix++;
    }

    final refined = <int, String>{};
    for (final entry in lineages.entries) {
      final id = entry.key;
      final lineage = entry.value;
      if (commonPrefix >= lineage.length) continue;

      String? picked;
      for (var i = commonPrefix; i < lineage.length; i++) {
        final node = lineage[i];
        if (node.taxId == id && i + 1 < lineage.length) continue;
        final rankLower = node.rank.trim().toLowerCase();
        if (rankLower.isNotEmpty &&
            rankLower != 'no rank' &&
            rankLower != 'clade' &&
            node.taxId != id) {
          picked = node.scientificName;
          break;
        }
      }
      picked ??= lineage[commonPrefix].taxId != id
          ? lineage[commonPrefix].scientificName
          : null;
      if (picked != null && picked.isNotEmpty) {
        refined[id] = picked;
      }
    }

    if (refined.length < 2 || refined.values.toSet().length < 2) {
      return const {};
    }
    return refined;
  }

  static bool _shouldReplaceMatch(
    ScannedTaxonMatch existing,
    ScannedTaxonMatch candidate,
  ) {
    if (existing.isFuzzyMatch != candidate.isFuzzyMatch) {
      return !candidate.isFuzzyMatch;
    }
    return _scanNameClassPriority(candidate.nameClass) >
        _scanNameClassPriority(existing.nameClass);
  }

  static bool _isBetterTypoHit({
    required _ScanCandidateHit candidate,
    required int candidateDist,
    required _ScanCandidateHit currentBest,
    required int currentBestDist,
  }) {
    if (candidateDist != currentBestDist) {
      return candidateDist < currentBestDist;
    }
    final candPriority = _scanNameClassPriority(candidate.nameClass);
    final bestPriority = _scanNameClassPriority(currentBest.nameClass);
    if (candPriority != bestPriority) {
      return candPriority > bestPriority;
    }
    final candRank = taxonomicRankOrder(candidate.rank) ?? 999;
    final bestRank = taxonomicRankOrder(currentBest.rank) ?? 999;
    if (candRank != bestRank) {
      return candRank < bestRank;
    }
    return candidate.taxId < currentBest.taxId;
  }

  static int _scanNameClassPriority(String nameClass) {
    return switch (nameClass.trim().toLowerCase()) {
      'scientific name' => 3,
      'synonym' => 2,
      'equivalent name' => 1,
      _ => 0,
    };
  }

  static ({String initial, String epithet})? _parseAbbreviatedBinomial(
    String rawText,
  ) {
    final trimmed = _normalizeSpaces(rawText);
    final match = _abbreviatedBinomialPattern.firstMatch(trimmed);
    if (match == null) return null;
    final initial = match.group(1)!.toLowerCase();
    final epithet = match.group(2)!.toLowerCase();
    if (epithet.length < 3) return null;
    return (initial: initial, epithet: epithet);
  }

  static String _normalizeSpaces(String value) {
    return value.trim().replaceAll(_whitespacePattern, ' ');
  }

  static String _escapeSqlLike(String value) {
    return value
        .replaceAll(r'\', r'\\')
        .replaceAll('%', r'\%')
        .replaceAll('_', r'\_');
  }

  static int? _tryParseTaxIdQuery(String trimmedQuery) {
    final stripped = trimmedQuery.replaceFirst(_taxIdPrefixPattern, '').trim();
    if (stripped.isEmpty || !_asciiDigitsPattern.hasMatch(stripped)) {
      return null;
    }
    final id = int.tryParse(stripped);
    if (id == null || id <= 0) return null;
    return id;
  }

  static String _filterClause(NameFilter filter) {
    return switch (filter) {
      NameFilter.all => '',
      NameFilter.scientific =>
        "AND n.name_class IN ('scientific name', 'synonym', 'equivalent name')",
      NameFilter.common =>
        "AND n.name_class IN ('common name', 'genbank common name', 'blast name')",
    };
  }

  static ({String lower, String upper})? _prefixRangeBounds(String query) {
    final lower = query.toLowerCase();
    if (lower.isEmpty) return null;
    final lastCode = lower.codeUnitAt(lower.length - 1);
    if (lastCode >= 0xFFFF) return null;
    final upper =
        lower.substring(0, lower.length - 1) + String.fromCharCode(lastCode + 1);
    return (lower: lower, upper: upper);
  }

  static List<String> _buildSelectiveTypoWordGroups(String query) {
    final clean = query.replaceAll('"', '').trim();
    if (clean.length < 4) return const [];

    final words = clean
        .split(_whitespacePattern)
        .where((w) => w.length >= 3)
        .toList();

    if (words.isEmpty) {
      if (clean.length == 4) {
        return ['("${clean.substring(0, 3)}" OR "${clean.substring(1, 4)}")'];
      }
      final halfLen = (clean.length ~/ 2).clamp(3, 5);
      final left = clean.substring(0, halfLen);
      final right = clean.substring(clean.length - halfLen);
      return [left == right ? '"$left"' : '("$left" OR "$right")'];
    }

    final groups = <String>[];
    for (final w in words) {
      if (w.length == 3) {
        groups.add('"$w"');
      } else if (w.length == 4) {
        groups.add('("${w.substring(0, 3)}" OR "${w.substring(1, 4)}")');
      } else {
        final halfLen = (w.length ~/ 2).clamp(3, 5);
        final left = w.substring(0, halfLen);
        final right = w.substring(w.length - halfLen);
        groups.add(left == right ? '"$left"' : '("$left" OR "$right")');
      }
    }
    return groups;
  }

  static TaxonNode _rowToNode(Row r) {
    return TaxonNode(
      taxId: r['tax_id'] as int,
      parentTaxId: r['parent_tax_id'] as int,
      rank: r['rank'] as String,
      scientificName: r['scientific_name'] as String,
      childCount: r['child_count'] as int,
    );
  }
}

class _BulkIngestSession {
  _BulkIngestSession(this.db, this.onProgress);

  final Database db;
  final void Function(IngestProgress progress)? onProgress;
  var nodeCount = 0;
  var nameCount = 0;

  PreparedStatement prepareNodeInsert() {
    onProgress?.call(
      const IngestProgress(
        stage: IngestStage.parsingNodes,
        message: 'Parsing nodes.dmp...',
      ),
    );
    return db.prepare(
      'INSERT OR REPLACE INTO nodes (tax_id, parent_tax_id, rank) VALUES (?, ?, ?);',
    );
  }

  void addNodeLine(PreparedStatement stmt, String line) {
    final parsed = parseNodesLine(line);
    if (parsed == null) return;
    stmt.execute([parsed.taxId, parsed.parentTaxId, parsed.rank]);
    nodeCount++;
    if (nodeCount % 250000 == 0) {
      onProgress?.call(
        IngestProgress(
          stage: IngestStage.parsingNodes,
          message: 'Loaded $nodeCount taxa...',
        ),
      );
    }
  }

  PreparedStatement prepareNameInsert() {
    onProgress?.call(
      const IngestProgress(
        stage: IngestStage.parsingNames,
        message: 'Parsing names.dmp...',
      ),
    );
    return db.prepare(
      'INSERT INTO names (tax_id, name_txt, name_class) VALUES (?, ?, ?);',
    );
  }

  void addNameLine(PreparedStatement stmt, String line) {
    final parsed = parseNamesLine(line);
    if (parsed == null) return;
    stmt.execute([parsed.taxId, parsed.nameTxt, parsed.nameClass]);
    nameCount++;
    if (nameCount % 250000 == 0) {
      onProgress?.call(
        IngestProgress(
          stage: IngestStage.parsingNames,
          message: 'Loaded $nameCount names...',
        ),
      );
    }
  }

  ({int nodeCount, int nameCount}) commitWithIndexesAndMetadata({
    required bool compactImport,
    required Map<String, String> metadata,
  }) {
    final counts = TaxonomyRepository._buildIndexesAndMetadata(
      db: db,
      nodeCount: nodeCount,
      nameCount: nameCount,
      compactImport: compactImport,
      metadata: metadata,
      onProgress: onProgress,
    );
    db.execute('COMMIT;');
    return counts;
  }
}

class _CandidateRow {
  const _CandidateRow({
    required this.taxId,
    required this.nameTxt,
    required this.nameClass,
    required this.scientificName,
    required this.rank,
  });

  factory _CandidateRow.fromSql(Row r) {
    return _CandidateRow(
      taxId: r['tax_id'] as int,
      nameTxt: r['name_txt'] as String,
      nameClass: r['name_class'] as String,
      scientificName: r['scientific_name'] as String,
      rank: r['rank'] as String,
    );
  }

  final int taxId;
  final String nameTxt;
  final String nameClass;
  final String scientificName;
  final String rank;
}

class _ScanCandidateHit {
  const _ScanCandidateHit({
    required this.taxId,
    required this.matchedName,
    required this.nameClass,
    required this.scientificName,
    required this.rank,
    this.parentName,
    this.isFuzzyMatch = false,
  });

  factory _ScanCandidateHit.fromSql(Row r, {bool isFuzzyMatch = false}) {
    final taxId = r['tax_id'] as int;
    final parentTaxId = r['parent_tax_id'] as int;
    final rawParent = r['parent_name'] as String?;
    final parentName = (taxId != parentTaxId &&
            rawParent != null &&
            rawParent.isNotEmpty)
        ? rawParent
        : null;
    return _ScanCandidateHit(
      taxId: taxId,
      matchedName: r['name_txt'] as String,
      nameClass: r['name_class'] as String,
      scientificName: r['scientific_name'] as String,
      rank: r['rank'] as String,
      parentName: parentName,
      isFuzzyMatch: isFuzzyMatch,
    );
  }

  final int taxId;
  final String matchedName;
  final String nameClass;
  final String scientificName;
  final String rank;
  final String? parentName;
  final bool isFuzzyMatch;
}
