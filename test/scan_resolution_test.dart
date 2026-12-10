import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:ncbi_taxonomy_explorer/data/models.dart';
import 'package:ncbi_taxonomy_explorer/data/taxonomy_database.dart';
import 'package:ncbi_taxonomy_explorer/scanner/ocr_models.dart';
import 'package:ncbi_taxonomy_explorer/state/search_worker.dart';
import 'package:ncbi_taxonomy_explorer/state/taxonomy_controller.dart';
import 'package:path/path.dart' as p;

const _baseNodesDmp = [
  '1\t|\t1\t|\tno rank\t|\t\t|\t8\t|',
  '131567\t|\t1\t|\tno rank\t|\t\t|\t8\t|',
  '2759\t|\t131567\t|\tsuperkingdom\t|\t\t|\t0\t|',
  '2\t|\t131567\t|\tsuperkingdom\t|\t\t|\t0\t|',
  '33208\t|\t2759\t|\tkingdom\t|\t\t|\t0\t|',
  '33090\t|\t2759\t|\tkingdom\t|\t\t|\t0\t|',
  '4751\t|\t2759\t|\tkingdom\t|\t\t|\t0\t|',
  '40674\t|\t33208\t|\tclass\t|\t\t|\t0\t|',
  '9604\t|\t40674\t|\tfamily\t|\t\t|\t0\t|',
  '9605\t|\t9604\t|\tgenus\t|\t\t|\t0\t|',
  '9606\t|\t9605\t|\tspecies\t|\t\t|\t0\t|',
  '9681\t|\t40674\t|\tfamily\t|\t\t|\t0\t|',
  '9685\t|\t9681\t|\tspecies\t|\t\t|\t0\t|',
  '9686\t|\t9685\t|\tsubspecies\t|\t\t|\t0\t|',
  '561\t|\t2\t|\tgenus\t|\t\t|\t0\t|',
  '562\t|\t561\t|\tspecies\t|\t\t|\t0\t|',
  '83333\t|\t562\t|\tno rank\t|\t\t|\t0\t|',
  '83334\t|\t562\t|\tstrain\t|\t\t|\t0\t|',
  '5478\t|\t4751\t|\tspecies\t|\t\t|\t0\t|',
  '7227\t|\t33208\t|\tspecies\t|\t\t|\t0\t|',
];

const _baseNamesDmp = [
  '1\t|\troot\t|\t\t|\tscientific name\t|',
  '131567\t|\tcellular organisms\t|\t\t|\tscientific name\t|',
  '2759\t|\tEukaryota\t|\t\t|\tscientific name\t|',
  '2\t|\tBacteria\t|\t\t|\tscientific name\t|',
  '33208\t|\tMetazoa\t|\t\t|\tscientific name\t|',
  '33090\t|\tViridiplantae\t|\t\t|\tscientific name\t|',
  '4751\t|\tFungi\t|\t\t|\tscientific name\t|',
  '40674\t|\tMammalia\t|\t\t|\tscientific name\t|',
  '9604\t|\tHominidae\t|\t\t|\tscientific name\t|',
  '9605\t|\tHomo\t|\t\t|\tscientific name\t|',
  '9606\t|\tHomo sapiens\t|\t\t|\tscientific name\t|',
  '9606\t|\thuman\t|\t\t|\tgenbank common name\t|',
  '9606\t|\tHsap\t|\t\t|\tequivalent name\t|',
  '9681\t|\tFelidae\t|\t\t|\tscientific name\t|',
  '9685\t|\tFelis catus\t|\t\t|\tscientific name\t|',
  '9685\t|\tFelis silvestris catus\t|\t\t|\tsynonym\t|',
  '9685\t|\tdomestic cat\t|\t\t|\tgenbank common name\t|',
  '9686\t|\tFelis catus domesticus\t|\t\t|\tsubspecies\t|',
  '561\t|\tEscherichia\t|\t\t|\tscientific name\t|',
  '562\t|\tEscherichia coli\t|\t\t|\tscientific name\t|',
  '562\t|\tEcoliAlias\t|\t\t|\tsynonym\t|',
  '83333\t|\tEscherichia coli K-12\t|\t\t|\tscientific name\t|',
  '83333\t|\tK12Alias\t|\t\t|\tsynonym\t|',
  '83334\t|\tEscherichia coli O157:H7\t|\t\t|\tscientific name\t|',
  '83334\t|\tO157Alias\t|\t\t|\tsynonym\t|',
  '5478\t|\t[Candida] glabrata\t|\t\t|\tscientific name\t|',
  '7227\t|\tDrosophila melanogaster\t|\t\t|\tscientific name\t|',
  '7227\t|\tDrosophila ampelophila\t|\t\t|\tequivalent name\t|',
  '7227\t|\tDrosophila ampelophila\t|\t\t|\tsynonym\t|',
];

class _ThrowingScanWorker extends SearchWorker {
  @override
  bool get isRunning => true;

  @override
  Future<List<ScannedTaxonMatch>> resolveScannedCandidates({
    required List<ScanLookupQuery> queries,
    required bool hideNonSpecific,
    required bool hideSubspecies,
  }) async {
    throw StateError('Simulated worker crash');
  }
}

void main() {
  group('TaxonomyRepository.resolveScannedCandidates', () {
    test('returns empty for empty queries and resolves exact batches cleanly',
        () {
      final repo = TaxonomyRepository.openInMemory();
      addTearDown(repo.close);
      TaxonomyRepository.populateFromLines(
        db: repo.db,
        nodesLines: _baseNodesDmp,
        namesLines: const [
          '1\t|\troot\t|\t\t|\tscientific name\t|',
          '131567\t|\tcellular organisms\t|\t\t|\tscientific name\t|',
          '2759\t|\tEukaryota\t|\t\t|\tscientific name\t|',
          '2\t|\tBacteria\t|\t\t|\tscientific name\t|',
          '33208\t|\tMetazoa\t|\t\t|\tscientific name\t|',
          '33090\t|\tViridiplantae\t|\t\t|\tscientific name\t|',
          '4751\t|\tFungi\t|\t\t|\tscientific name\t|',
          '40674\t|\tMammalia\t|\t\t|\tscientific name\t|',
          '9604\t|\tHominidae\t|\t\t|\tscientific name\t|',
          '9605\t|\tHomo\t|\t\t|\tscientific name\t|',
          '9606\t|\tHomo sapiens\t|\t\t|\tscientific name\t|',
          '9681\t|\tFelidae\t|\t\t|\tscientific name\t|',
          '9685\t|\tFelis catus\t|\t\t|\tscientific name\t|',
          '9685\t|\tFelis silvestris catus\t|\t\t|\tsynonym\t|',
          '561\t|\tEscherichia\t|\t\t|\tscientific name\t|',
          '562\t|\tEscherichia coli\t|\t\t|\tscientific name\t|',
          '5478\t|\t[Candida] glabrata\t|\t\t|\tscientific name\t|',
          '7227\t|\tDrosophila melanogaster\t|\t\t|\tscientific name\t|',
          '7227\t|\tDrosophila ampelophila\t|\t\t|\tequivalent name\t|',
          '7227\t|\tDrosophila ampelophila\t|\t\t|\tsynonym\t|',
        ],
      );

      expect(repo.resolveScannedCandidates(const []), isEmpty);

      final matches = repo.resolveScannedCandidates(const [
        ScanLookupQuery(
          candidateKey: 'homo sapiens',
          text: 'Homo sapiens',
          kind: ScanCandidateKind.binomial,
        ),
        // Duplicate (candidateKey, kind) should be deduplicated.
        ScanLookupQuery(
          candidateKey: 'homo sapiens',
          text: 'Homo sapiens',
          kind: ScanCandidateKind.binomial,
        ),
        ScanLookupQuery(
          candidateKey: 'felis silvestris catus',
          text: 'Felis silvestris catus',
          kind: ScanCandidateKind.trinomial,
        ),
        ScanLookupQuery(
          candidateKey: 'candida glabrata',
          text: 'Candida glabrata',
          kind: ScanCandidateKind.binomial,
        ),
        ScanLookupQuery(
          candidateKey: 'felidae',
          text: 'Felidae',
          kind: ScanCandidateKind.uninomial,
        ),
        ScanLookupQuery(
          candidateKey: 'drosophila ampelophila',
          text: 'Drosophila ampelophila',
          kind: ScanCandidateKind.binomial,
        ),
      ]);

      expect(matches, hasLength(5));

      final byKey = {for (final m in matches) m.candidateKey: m};
      expect(byKey['homo sapiens']!.taxId, 9606);
      expect(byKey['homo sapiens']!.nameClass, 'scientific name');
      expect(byKey['homo sapiens']!.parentName, 'Homo');
      expect(byKey['homo sapiens']!.isFuzzyMatch, isFalse);
      expect(byKey['homo sapiens']!.disambiguatingClade, isNull);

      expect(byKey['felis silvestris catus']!.taxId, 9685);
      expect(byKey['felis silvestris catus']!.scientificName, 'Felis catus');
      expect(byKey['felis silvestris catus']!.nameClass, 'synonym');
      expect(byKey['felis silvestris catus']!.parentName, 'Felidae');

      expect(byKey['candida glabrata']!.taxId, 5478);
      expect(byKey['candida glabrata']!.matchedName, '[Candida] glabrata');
      expect(byKey['candida glabrata']!.candidateKey, 'candida glabrata');

      expect(byKey['felidae']!.taxId, 9681);
      expect(byKey['felidae']!.rank, 'family');
      expect(byKey['felidae']!.parentName, 'Mammalia');

      expect(byKey['drosophila ampelophila']!.taxId, 7227);
      expect(byKey['drosophila ampelophila']!.nameClass, 'synonym');
    });

    test('chunks exact lookup batches > 200 bindings without parameter overflow',
        () {
      final repo = TaxonomyRepository.openInMemory();
      addTearDown(repo.close);

      final nodesLines = <String>[
        '1\t|\t1\t|\tno rank\t|\t\t|\t8\t|',
        '561\t|\t1\t|\tgenus\t|\t\t|\t0\t|',
      ];
      final namesLines = <String>[
        '1\t|\troot\t|\t\t|\tscientific name\t|',
        '561\t|\tAlpha\t|\t\t|\tscientific name\t|',
      ];
      final queries = <ScanLookupQuery>[];
      for (var i = 0; i < 215; i++) {
        final taxId = 1000 + i;
        final name = 'Alpha species_$i';
        nodesLines.add('$taxId\t|\t561\t|\tspecies\t|\t\t|\t0\t|');
        namesLines.add('$taxId\t|\t$name\t|\t\t|\tscientific name\t|');
        queries.add(
          ScanLookupQuery(
            candidateKey: name.toLowerCase(),
            text: name,
            kind: ScanCandidateKind.binomial,
          ),
        );
      }

      TaxonomyRepository.populateFromLines(
        db: repo.db,
        nodesLines: nodesLines,
        namesLines: namesLines,
      );

      final matches = repo.resolveScannedCandidates(queries);
      expect(matches, hasLength(215));
      expect(matches.first.taxId, 1000);
      expect(matches.last.taxId, 1214);
    });

    test('EXPLAIN QUERY PLAN uses idx_names_txt_nocase without full table SCAN',
        () {
      final repo = TaxonomyRepository.openInMemory();
      addTearDown(repo.close);
      TaxonomyRepository.populateFromLines(
        db: repo.db,
        nodesLines: _baseNodesDmp,
        namesLines: _baseNamesDmp,
      );

      final planRows = repo.db.select(
        '''
        EXPLAIN QUERY PLAN
        SELECT n.name_txt, n.name_class, nd.tax_id, nd.parent_tax_id,
               nd.scientific_name, nd.rank, p.scientific_name AS parent_name
        FROM names n
        JOIN nodes nd ON nd.tax_id = n.tax_id
        LEFT JOIN nodes p ON p.tax_id = nd.parent_tax_id
        WHERE n.name_txt COLLATE NOCASE IN (?, ?, ?)
          AND n.name_class IN ('scientific name', 'synonym', 'equivalent name');
        ''',
        ['Homo sapiens', '[Homo] sapiens', 'Felidae'],
      );

      final details = planRows
          .map((r) => '${r['detail']}')
          .join('\n')
          .toLowerCase();
      expect(details, contains('idx_names_txt_nocase'));
      expect(details, isNot(contains('scan n ')));
      expect(details, isNot(contains('scan names')));
    });

    test(
        'uninomial queries exclude species, infraspecific ranks, multi-word names, and common names',
        () {
      final repo = TaxonomyRepository.openInMemory();
      addTearDown(repo.close);
      TaxonomyRepository.populateFromLines(
        db: repo.db,
        nodesLines: _baseNodesDmp,
        namesLines: _baseNamesDmp,
      );

      final matches = repo.resolveScannedCandidates(
        const [
          ScanLookupQuery(
            candidateKey: 'human',
            text: 'human',
            kind: ScanCandidateKind.uninomial,
          ),
          ScanLookupQuery(
            candidateKey: 'hsap',
            text: 'Hsap',
            kind: ScanCandidateKind.uninomial,
          ),
          ScanLookupQuery(
            candidateKey: 'ecolialias',
            text: 'EcoliAlias',
            kind: ScanCandidateKind.uninomial,
          ),
          ScanLookupQuery(
            candidateKey: 'o157alias',
            text: 'O157Alias',
            kind: ScanCandidateKind.uninomial,
          ),
          ScanLookupQuery(
            candidateKey: 'k12alias',
            text: 'K12Alias',
            kind: ScanCandidateKind.uninomial,
          ),
          ScanLookupQuery(
            candidateKey: 'homo',
            text: 'Homo',
            kind: ScanCandidateKind.uninomial,
          ),
          ScanLookupQuery(
            candidateKey: 'mammalia',
            text: 'Mammalia',
            kind: ScanCandidateKind.uninomial,
          ),
        ],
        hideSubspecies: false,
      );

      expect(matches.map((m) => m.candidateKey).toList(), ['homo', 'mammalia']);
      expect(matches.map((m) => m.taxId).toList(), [9605, 40674]);
    });

    test('respects hideNonSpecific and hideSubspecies filters', () {
      final repo = TaxonomyRepository.openInMemory();
      addTearDown(repo.close);

      final nodesLines = <String>[
        ..._baseNodesDmp,
        '10\t|\t2\t|\tspecies\t|\t\t|\t0\t|',
        '11\t|\t2\t|\tspecies\t|\t\t|\t0\t|',
      ];
      final namesLines = <String>[
        ..._baseNamesDmp.where((line) => !line.startsWith('9686\t|')),
        '9686\t|\tFelis catus domesticus\t|\t\t|\tscientific name\t|',
        '10\t|\tBacillus sp. 123\t|\t\t|\tscientific name\t|',
        '11\t|\tCandidatus Pelagibacter ubique\t|\t\t|\tscientific name\t|',
      ];

      TaxonomyRepository.populateFromLines(
        db: repo.db,
        nodesLines: nodesLines,
        namesLines: namesLines,
      );

      const queries = [
        ScanLookupQuery(
          candidateKey: 'bacillus sp. 123',
          text: 'Bacillus sp. 123',
          kind: ScanCandidateKind.trinomial,
        ),
        ScanLookupQuery(
          candidateKey: 'candidatus pelagibacter ubique',
          text: 'Candidatus Pelagibacter ubique',
          kind: ScanCandidateKind.trinomial,
        ),
        ScanLookupQuery(
          candidateKey: 'escherichia coli k-12',
          text: 'Escherichia coli K-12',
          kind: ScanCandidateKind.trinomial,
        ),
        ScanLookupQuery(
          candidateKey: 'escherichia coli o157:h7',
          text: 'Escherichia coli O157:H7',
          kind: ScanCandidateKind.trinomial,
        ),
        ScanLookupQuery(
          candidateKey: 'felis catus domesticus',
          text: 'Felis catus domesticus',
          kind: ScanCandidateKind.trinomial,
        ),
        ScanLookupQuery(
          candidateKey: 'felis silvestris catus',
          text: 'Felis silvestris catus',
          kind: ScanCandidateKind.trinomial,
        ),
        ScanLookupQuery(
          candidateKey: 'escherichia coli',
          text: 'Escherichia coli',
          kind: ScanCandidateKind.binomial,
        ),
      ];

      final filtered = repo.resolveScannedCandidates(
        queries,
        hideNonSpecific: true,
        hideSubspecies: true,
      );
      expect(
        filtered.map((m) => m.taxId).toList(),
        [9685, 562],
      );

      final unfiltered = repo.resolveScannedCandidates(
        queries,
        hideNonSpecific: false,
        hideSubspecies: false,
      );
      expect(
        unfiltered.map((m) => m.taxId).toSet(),
        {10, 11, 83333, 83334, 9686, 9685, 562},
      );
    });

    test(
        'Pass 2 resolves abbreviated binomials (E. coli), caps top 3 per query and 6 per frame',
        () {
      final repo = TaxonomyRepository.openInMemory();
      addTearDown(repo.close);

      final nodesLines = <String>[
        '1\t|\t1\t|\tno rank\t|\t\t|\t8\t|',
        '131567\t|\t1\t|\tno rank\t|\t\t|\t8\t|',
        '2\t|\t131567\t|\tsuperkingdom\t|\t\t|\t0\t|',
        '2759\t|\t131567\t|\tsuperkingdom\t|\t\t|\t0\t|',
        '554915\t|\t2759\t|\tphylum\t|\t\t|\t0\t|',
        '562\t|\t2\t|\tspecies\t|\t\t|\t0\t|',
        '5759\t|\t554915\t|\tspecies\t|\t\t|\t0\t|',
        '549\t|\t2\t|\tspecies\t|\t\t|\t0\t|',
        '550\t|\t2\t|\tspecies\t|\t\t|\t0\t|',
        '83333\t|\t562\t|\tno rank\t|\t\t|\t0\t|',
        '599\t|\t2\t|\tspecies\t|\t\t|\t0\t|',
      ];
      final namesLines = <String>[
        '1\t|\troot\t|\t\t|\tscientific name\t|',
        '131567\t|\tcellular organisms\t|\t\t|\tscientific name\t|',
        '2\t|\tBacteria\t|\t\t|\tscientific name\t|',
        '2759\t|\tEukaryota\t|\t\t|\tscientific name\t|',
        '554915\t|\tEvosea\t|\t\t|\tscientific name\t|',
        '562\t|\tEscherichia coli\t|\t\t|\tscientific name\t|',
        '5759\t|\tEntamoeba coli\t|\t\t|\tscientific name\t|',
        '549\t|\tErwinia coli\t|\t\t|\tscientific name\t|',
        '550\t|\tEnterobacter coli\t|\t\t|\tscientific name\t|',
        '83333\t|\tEscherichia coli K-12\t|\t\t|\tscientific name\t|',
        '599\t|\tEscherichia sp. coli\t|\t\t|\tscientific name\t|',
      ];

      // Add 7 additional abbreviated targets A..H to verify the 6-per-frame cap.
      final extraQueries = <ScanLookupQuery>[];
      const letters = ['A', 'B', 'C', 'D', 'F', 'G', 'H'];
      const epithets = [
        'alpha',
        'bravo',
        'charlie',
        'delta',
        'foxtrot',
        'golf',
        'hotel',
      ];
      for (var i = 0; i < letters.length; i++) {
        final letter = letters[i];
        final epithet = epithets[i];
        final taxId = 7000 + i;
        final sciName = '${letter}genus $epithet';
        nodesLines.add('$taxId\t|\t2\t|\tspecies\t|\t\t|\t0\t|');
        namesLines.add('$taxId\t|\t$sciName\t|\t\t|\tscientific name\t|');
        extraQueries.add(
          ScanLookupQuery(
            candidateKey: '${letter.toLowerCase()}. $epithet',
            text: '$letter. $epithet',
            kind: ScanCandidateKind.abbreviatedBinomial,
          ),
        );
      }

      TaxonomyRepository.populateFromLines(
        db: repo.db,
        nodesLines: nodesLines,
        namesLines: namesLines,
      );

      final eColiMatches = repo.resolveScannedCandidates(const [
        ScanLookupQuery(
          candidateKey: 'e. coli',
          text: 'E. coli',
          kind: ScanCandidateKind.abbreviatedBinomial,
        ),
        ScanLookupQuery(
          candidateKey: 'e. co',
          text: 'E. co',
          kind: ScanCandidateKind.abbreviatedBinomial,
        ),
      ]);

      // Shorter canonical genus names come first, capped at 3:
      // Erwinia (7) < Entamoeba (9) < Enterobacter (12) (or Escherichia 11).
      expect(eColiMatches, hasLength(3));
      expect(
        eColiMatches.map((m) => m.scientificName).toList(),
        ['Erwinia coli', 'Entamoeba coli', 'Escherichia coli'],
      );
      // Multiple hits sharing candidateKey trigger homonym clade disambiguation.
      expect(
        eColiMatches.every((m) => m.disambiguatingClade != null),
        isTrue,
      );
      final entamoeba =
          eColiMatches.firstWhere((m) => m.scientificName == 'Entamoeba coli');
      final escherichia = eColiMatches
          .firstWhere((m) => m.scientificName == 'Escherichia coli');
      expect(entamoeba.disambiguatingClade, isNot(escherichia.disambiguatingClade));

      // Frame cap of 6 abbreviated queries: 7th ("H. hotel") is skipped.
      final cappedMatches = repo.resolveScannedCandidates(extraQueries);
      expect(cappedMatches, hasLength(6));
      expect(
        cappedMatches.any((m) => m.candidateKey == 'h. hotel'),
        isFalse,
      );
    });

    test(
        'Pass 3 resolves strict italic-OCR binomial typos and rejects 3+ edits / first-char mismatches',
        () {
      final repo = TaxonomyRepository.openInMemory();
      addTearDown(repo.close);

      final nodesLines = <String>[
        ..._baseNodesDmp,
        '999\t|\t9605\t|\tspecies\t|\t\t|\t0\t|',
      ];
      final namesLines = <String>[
        ..._baseNamesDmp,
        '999\t|\tHomo canis\t|\t\t|\tscientific name\t|',
      ];

      // Add 6 distinct binomial species so we can verify the 5-per-frame cap.
      for (var i = 0; i < 6; i++) {
        final taxId = 6000 + i;
        nodesLines.add('$taxId\t|\t2\t|\tspecies\t|\t\t|\t0\t|');
        namesLines.add(
          '$taxId\t|\tBacillus alphabeta$i\t|\t\t|\tscientific name\t|',
        );
      }

      TaxonomyRepository.populateFromLines(
        db: repo.db,
        nodesLines: nodesLines,
        namesLines: namesLines,
      );

      // 1-edit typo on >= 13-char binomial: Escherichla coli -> Escherichia coli.
      final oneEdit = repo.resolveScannedCandidates(const [
        ScanLookupQuery(
          candidateKey: 'escherichla coli',
          text: 'Escherichla coli',
          kind: ScanCandidateKind.binomial,
        ),
      ]);
      expect(oneEdit, hasLength(1));
      expect(oneEdit.first.taxId, 562);
      expect(oneEdit.first.scientificName, 'Escherichia coli');
      expect(oneEdit.first.isFuzzyMatch, isTrue);

      // 2-edit typo on >= 13-char binomial: Escherichla colli -> Escherichia coli.
      final twoEdits = repo.resolveScannedCandidates(const [
        ScanLookupQuery(
          candidateKey: 'escherichla colli',
          text: 'Escherichla colli',
          kind: ScanCandidateKind.binomial,
        ),
      ]);
      expect(twoEdits, hasLength(1));
      expect(twoEdits.first.taxId, 562);
      expect(twoEdits.first.scientificName, 'Escherichia coli');
      expect(twoEdits.first.isFuzzyMatch, isTrue);

      // Rejected: 3 edits, first-char mismatch, <13-char with 2 edits, short word.
      final rejected = repo.resolveScannedCandidates(const [
        ScanLookupQuery(
          candidateKey: 'escherichla colly',
          text: 'Escherichla colly',
          kind: ScanCandidateKind.binomial,
        ),
        ScanLookupQuery(
          candidateKey: 'fscherichia coli',
          text: 'Fscherichia coli',
          kind: ScanCandidateKind.binomial,
        ),
        ScanLookupQuery(
          candidateKey: 'hamo canls',
          text: 'Hamo canls',
          kind: ScanCandidateKind.binomial,
        ),
        ScanLookupQuery(
          candidateKey: 'homo cat',
          text: 'Homo cat',
          kind: ScanCandidateKind.binomial,
        ),
      ]);
      expect(rejected, isEmpty);

      // 1 edit on 10-char binomial (< 13): Homo canls -> Homo canis.
      final shortOneEdit = repo.resolveScannedCandidates(const [
        ScanLookupQuery(
          candidateKey: 'homo canls',
          text: 'Homo canls',
          kind: ScanCandidateKind.binomial,
        ),
      ]);
      expect(shortOneEdit, hasLength(1));
      expect(shortOneEdit.first.taxId, 999);
      expect(shortOneEdit.first.isFuzzyMatch, isTrue);

      // Cap of 5 unmatched binomial typo queries per frame: 6th is skipped.
      final sixTypoQueries = [
        for (var i = 0; i < 6; i++)
          ScanLookupQuery(
            candidateKey: 'bacillus alphabeta$i typo',
            text: 'Bacilluz alphabeta$i',
            kind: ScanCandidateKind.binomial,
          ),
      ];
      final capped = repo.resolveScannedCandidates(sixTypoQueries);
      expect(capped, hasLength(5));
      expect(
        capped.any((m) => m.scientificName == 'Bacillus alphabeta5'),
        isFalse,
      );
    });

    test(
        'Pass 4 disambiguates homonyms under Viridiplantae vs Metazoa and colliding Metazoa phyla',
        () {
      final repo = TaxonomyRepository.openInMemory();
      addTearDown(repo.close);

      TaxonomyRepository.populateFromLines(
        db: repo.db,
        nodesLines: const [
          '1\t|\t1\t|\tno rank\t|\t\t|\t8\t|',
          '131567\t|\t1\t|\tno rank\t|\t\t|\t8\t|',
          '2759\t|\t131567\t|\tsuperkingdom\t|\t\t|\t0\t|',
          '33090\t|\t2759\t|\tkingdom\t|\t\t|\t0\t|',
          '35493\t|\t33090\t|\tphylum\t|\t\t|\t0\t|',
          '3493\t|\t35493\t|\tgenus\t|\t\t|\t0\t|',
          '33208\t|\t2759\t|\tkingdom\t|\t\t|\t0\t|',
          '6447\t|\t33208\t|\tphylum\t|\t\t|\t0\t|',
          '180500\t|\t6447\t|\tgenus\t|\t\t|\t0\t|',
          '6656\t|\t33208\t|\tphylum\t|\t\t|\t0\t|',
          '7711\t|\t33208\t|\tphylum\t|\t\t|\t0\t|',
          '200001\t|\t6656\t|\tgenus\t|\t\t|\t0\t|',
          '200002\t|\t7711\t|\tgenus\t|\t\t|\t0\t|',
          '9606\t|\t7711\t|\tspecies\t|\t\t|\t0\t|',
        ],
        namesLines: const [
          '1\t|\troot\t|\t\t|\tscientific name\t|',
          '131567\t|\tcellular organisms\t|\t\t|\tscientific name\t|',
          '2759\t|\tEukaryota\t|\t\t|\tscientific name\t|',
          '33090\t|\tViridiplantae\t|\t\t|\tscientific name\t|',
          '35493\t|\tStreptophyta\t|\t\t|\tscientific name\t|',
          '3493\t|\tFicus\t|\t\t|\tscientific name\t|',
          '33208\t|\tMetazoa\t|\t\t|\tscientific name\t|',
          '6447\t|\tMollusca\t|\t\t|\tscientific name\t|',
          '180500\t|\tFicus\t|\t\t|\tscientific name\t|',
          '6656\t|\tArthropoda\t|\t\t|\tscientific name\t|',
          '7711\t|\tChordata\t|\t\t|\tscientific name\t|',
          '200001\t|\tOrestias\t|\t\t|\tscientific name\t|',
          '200002\t|\tOrestias\t|\t\t|\tscientific name\t|',
          '9606\t|\tHomo sapiens\t|\t\t|\tscientific name\t|',
        ],
      );

      final matches = repo.resolveScannedCandidates(const [
        ScanLookupQuery(
          candidateKey: 'ficus',
          text: 'Ficus',
          kind: ScanCandidateKind.uninomial,
        ),
        ScanLookupQuery(
          candidateKey: 'orestias',
          text: 'Orestias',
          kind: ScanCandidateKind.uninomial,
        ),
        ScanLookupQuery(
          candidateKey: 'homo sapiens',
          text: 'Homo sapiens',
          kind: ScanCandidateKind.binomial,
        ),
      ]);

      final ficus = matches.where((m) => m.candidateKey == 'ficus').toList();
      expect(ficus, hasLength(2));
      expect(
        {for (final m in ficus) m.taxId: m.disambiguatingClade},
        {3493: 'Viridiplantae', 180500: 'Metazoa'},
      );

      final orestias =
          matches.where((m) => m.candidateKey == 'orestias').toList();
      expect(orestias, hasLength(2));
      expect(
        {for (final m in orestias) m.taxId: m.disambiguatingClade},
        {200001: 'Arthropoda', 200002: 'Chordata'},
      );

      final homo =
          matches.firstWhere((m) => m.candidateKey == 'homo sapiens');
      expect(homo.disambiguatingClade, isNull);
    });
  });

  group('SearchWorker & TaxonomyController scan integration', () {
    test(
        'SearchWorker resolves scans off main isolate, coalesces rapid frames independently of search, and closes cleanly',
        () async {
      final tempDir = await Directory.systemTemp.createTemp('scan_worker_');
      final dbPath = p.join(tempDir.path, 'taxonomy.db');
      final worker = SearchWorker();
      try {
        final setupRepo = TaxonomyRepository.openFile(dbPath);
        TaxonomyRepository.populateFromLines(
          db: setupRepo.db,
          nodesLines: const [
            ..._baseNodesDmp,
            '3493\t|\t33090\t|\tgenus\t|\t\t|\t0\t|',
            '180500\t|\t33208\t|\tgenus\t|\t\t|\t0\t|',
          ],
          namesLines: const [
            ..._baseNamesDmp,
            '3493\t|\tFicus\t|\t\t|\tscientific name\t|',
            '180500\t|\tFicus\t|\t\t|\tscientific name\t|',
          ],
        );
        setupRepo.close();

        // Calling before start() returns empty cleanly.
        expect(
          await worker.resolveScannedCandidates(
            queries: const [
              ScanLookupQuery(
                candidateKey: 'homo sapiens',
                text: 'Homo sapiens',
                kind: ScanCandidateKind.binomial,
              ),
            ],
            hideNonSpecific: true,
            hideSubspecies: true,
          ),
          isEmpty,
        );

        await worker.start(dbPath);
        expect(worker.isRunning, isTrue);

        // Full multi-pass resolution across isolate wire boundary.
        final singleResult = await worker.resolveScannedCandidates(
          queries: const [
            ScanLookupQuery(
              candidateKey: 'candida glabrata',
              text: 'Candida glabrata',
              kind: ScanCandidateKind.binomial,
            ),
            ScanLookupQuery(
              candidateKey: 'e. coli',
              text: 'E. coli',
              kind: ScanCandidateKind.abbreviatedBinomial,
            ),
            ScanLookupQuery(
              candidateKey: 'escherichla coli',
              text: 'Escherichla coli',
              kind: ScanCandidateKind.binomial,
            ),
            ScanLookupQuery(
              candidateKey: 'ficus',
              text: 'Ficus',
              kind: ScanCandidateKind.uninomial,
            ),
          ],
          hideNonSpecific: true,
          hideSubspecies: true,
        );
        expect(singleResult.length, 5);
        expect(
          singleResult
              .firstWhere((m) => m.candidateKey == 'candida glabrata')
              .taxId,
          5478,
        );
        expect(
          singleResult.firstWhere((m) => m.candidateKey == 'e. coli').taxId,
          562,
        );
        final fuzzyHit = singleResult
            .firstWhere((m) => m.candidateKey == 'escherichla coli');
        expect(fuzzyHit.taxId, 562);
        expect(fuzzyHit.isFuzzyMatch, isTrue);
        final ficusClades = singleResult
            .where((m) => m.candidateKey == 'ficus')
            .map((m) => m.disambiguatingClade)
            .toSet();
        expect(ficusClades, {'Viridiplantae', 'Metazoa'});

        // Coalesce 10 rapid unawaited scan frames alongside an independent search.
        final searchFuture = worker.search(
          query: 'Homo sapiens',
          filter: NameFilter.all,
          hideNonSpecific: true,
          hideSubspecies: true,
        );
        final scanFutures = <Future<List<ScannedTaxonMatch>>>[
          for (var i = 0; i < 9; i++)
            worker.resolveScannedCandidates(
              queries: const [
                ScanLookupQuery(
                  candidateKey: 'felidae',
                  text: 'Felidae',
                  kind: ScanCandidateKind.uninomial,
                ),
              ],
              hideNonSpecific: true,
              hideSubspecies: true,
            ),
          worker.resolveScannedCandidates(
            queries: const [
              ScanLookupQuery(
                candidateKey: 'homo sapiens',
                text: 'Homo sapiens',
                kind: ScanCandidateKind.binomial,
              ),
            ],
            hideNonSpecific: true,
            hideSubspecies: true,
          ),
        ];

        final searchResults = await searchFuture;
        final scanResponses = await Future.wait(scanFutures);
        expect(searchResults, isNotEmpty);
        expect(searchResults.first.taxId, 9606);
        expect(scanResponses, hasLength(10));
        expect(scanResponses.last, hasLength(1));
        expect(scanResponses.last.first.taxId, 9606);

        await worker.close();
        File(dbPath).deleteSync();
      } finally {
        await worker.close();
        if (tempDir.existsSync()) {
          tempDir.deleteSync(recursive: true);
        }
      }
    });

    test(
        'TaxonomyController.resolveScannedCandidates delegates to SearchWorker, supports in-memory repos, and falls back on worker errors',
        () async {
      // 1) File-backed DB with running SearchWorker via TaxonomyController.init().
      final tempDir = await Directory.systemTemp.createTemp('scan_ctrl_');
      final worker = SearchWorker();
      final controller = TaxonomyController(
        supportDirProvider: () async => tempDir,
        searchWorker: worker,
      );
      try {
        final dbPath = p.join(tempDir.path, 'taxonomy.db');
        final setupRepo = TaxonomyRepository.openFile(dbPath);
        TaxonomyRepository.populateFromLines(
          db: setupRepo.db,
          nodesLines: _baseNodesDmp,
          namesLines: _baseNamesDmp,
        );
        setupRepo.close();

        await controller.init();
        expect(controller.hasDatabase, isTrue);

        final workerMatches = await controller.resolveScannedCandidates(const [
          ScanLookupQuery(
            candidateKey: 'homo sapiens',
            text: 'Homo sapiens',
            kind: ScanCandidateKind.binomial,
          ),
          ScanLookupQuery(
            candidateKey: 'escherichia coli o157:h7',
            text: 'Escherichia coli O157:H7',
            kind: ScanCandidateKind.trinomial,
          ),
        ]);
        // Controller defaults to hideSubspecies = true.
        expect(workerMatches.map((m) => m.taxId).toList(), [9606]);
        expect(controller.query, isEmpty);
        expect(controller.searchResults, isEmpty);

        // Explicit override shows subspecies.
        final withSubspecies = await controller.resolveScannedCandidates(
          const [
            ScanLookupQuery(
              candidateKey: 'escherichia coli o157:h7',
              text: 'Escherichia coli O157:H7',
              kind: ScanCandidateKind.trinomial,
            ),
          ],
          hideSubspecies: false,
        );
        expect(withSubspecies.map((m) => m.taxId).toList(), [83334]);

        await controller.flushPendingPreferences();
      } finally {
        controller.dispose();
        await worker.close();
        if (tempDir.existsSync()) {
          tempDir.deleteSync(recursive: true);
        }
      }

      // 2) In-memory repository path (worker not running).
      final memRepo = TaxonomyRepository.openInMemory();
      TaxonomyRepository.populateFromLines(
        db: memRepo.db,
        nodesLines: _baseNodesDmp,
        namesLines: _baseNamesDmp,
      );
      final memController = TaxonomyController(repository: memRepo);
      await memController.init();
      final memMatches = await memController.resolveScannedCandidates(const [
        ScanLookupQuery(
          candidateKey: 'felidae',
          text: 'Felidae',
          kind: ScanCandidateKind.uninomial,
        ),
      ]);
      expect(memMatches.map((m) => m.taxId).toList(), [9681]);
      memController.dispose();

      // 3) Fallback to repository when SearchWorker throws.
      final fallbackRepo = TaxonomyRepository.openInMemory();
      TaxonomyRepository.populateFromLines(
        db: fallbackRepo.db,
        nodesLines: _baseNodesDmp,
        namesLines: _baseNamesDmp,
      );
      final fallbackController = TaxonomyController(
        repository: fallbackRepo,
        searchWorker: _ThrowingScanWorker(),
      );
      await fallbackController.init();
      final fallbackMatches =
          await fallbackController.resolveScannedCandidates(const [
        ScanLookupQuery(
          candidateKey: 'homo sapiens',
          text: 'Homo sapiens',
          kind: ScanCandidateKind.binomial,
        ),
      ]);
      expect(fallbackMatches.map((m) => m.taxId).toList(), [9606]);
      fallbackController.dispose();
    });
  });
}
