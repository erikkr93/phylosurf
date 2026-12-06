enum NameFilter { all, scientific, common }

class TaxonNode {
  const TaxonNode({
    required this.taxId,
    required this.parentTaxId,
    required this.rank,
    required this.scientificName,
    required this.childCount,
  });

  final int taxId;
  final int parentTaxId;
  final String rank;
  final String scientificName;
  final int childCount;
}

class TaxonName {
  const TaxonName({
    required this.nameTxt,
    required this.nameClass,
  });

  final String nameTxt;
  final String nameClass;
}

class TaxonDetails {
  const TaxonDetails({
    required this.node,
    required this.names,
    required this.lineage,
    required this.children,
  });

  final TaxonNode node;
  final List<TaxonName> names;
  final List<TaxonNode> lineage;
  final List<TaxonNode> children;
}

class SearchResult {
  const SearchResult({
    required this.taxId,
    required this.matchedName,
    required this.nameClass,
    required this.scientificName,
    required this.rank,
    required this.score,
  });

  final int taxId;
  final String matchedName;
  final String nameClass;
  final String scientificName;
  final String rank;
  final double score;
}

class DatabaseStatus {
  const DatabaseStatus({
    required this.exists,
    required this.dbPath,
    this.nodeCount = 0,
    this.nameCount = 0,
    this.etag,
    this.lastModified,
    this.updatedAt,
    this.compactImport = false,
    this.dbSizeBytes,
  });

  final bool exists;
  final String dbPath;
  final int nodeCount;
  final int nameCount;
  final String? etag;
  final String? lastModified;
  final DateTime? updatedAt;
  final bool compactImport;
  final int? dbSizeBytes;
}

enum SyncOutcome { updated, upToDate, failed, alreadyRunning }

class SyncResult {
  const SyncResult({
    required this.outcome,
    this.message,
    this.nodeCount,
    this.nameCount,
  });

  final SyncOutcome outcome;
  final String? message;
  final int? nodeCount;
  final int? nameCount;
}

class SavedTaxon {
  const SavedTaxon({
    required this.taxId,
    required this.scientificName,
    required this.rank,
    this.commonName,
  });

  factory SavedTaxon.fromJson(Map<String, dynamic> json) {
    final rawTaxId = json['taxId'];
    final taxId = switch (rawTaxId) {
      int v => v,
      num v => v.toInt(),
      String v => int.tryParse(v.trim()) ?? 0,
      _ => 0,
    };
    final rawName = json['scientificName'];
    final scientificName = rawName is String ? rawName : '';
    final rawRank = json['rank'];
    final rank = rawRank is String ? rawRank : 'no rank';
    final rawCommon = json['commonName'];
    final commonName =
        rawCommon is String && rawCommon.isNotEmpty ? rawCommon : null;
    return SavedTaxon(
      taxId: taxId,
      scientificName: scientificName,
      rank: rank,
      commonName: commonName,
    );
  }

  final int taxId;
  final String scientificName;
  final String rank;
  final String? commonName;

  Map<String, Object?> toJson() => {
    'taxId': taxId,
    'scientificName': scientificName,
    'rank': rank,
    if (commonName != null && commonName!.isNotEmpty) 'commonName': commonName,
  };

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is SavedTaxon &&
            taxId == other.taxId &&
            scientificName == other.scientificName &&
            rank == other.rank &&
            commonName == other.commonName;
  }

  @override
  int get hashCode => Object.hash(taxId, scientificName, rank, commonName);
}

enum IngestStage {
  checking,
  downloading,
  extracting,
  parsingNodes,
  parsingNames,
  indexing,
  finalizing,
  done,
}

class IngestProgress {
  const IngestProgress({
    required this.stage,
    required this.message,
    this.fraction,
  });

  final IngestStage stage;
  final String message;
  final double? fraction;
}
