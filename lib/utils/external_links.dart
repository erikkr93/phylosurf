import 'package:url_launcher/url_launcher.dart';

import '../data/models.dart';

Uri buildGoogleSearchUri(String scientificName) {
  return Uri.https('www.google.com', '/search', {'q': scientificName.trim()});
}

Uri buildNcbiTaxonomyUri(int taxId) {
  return Uri.https('www.ncbi.nlm.nih.gov', '/datasets/taxonomy/$taxId/');
}

String buildGeminiSummaryPrompt(TaxonNode taxon) {
  final rankPart = taxon.rank != 'no rank' ? '${taxon.rank} ' : '';
  return 'Summarize the main facts about the ${rankPart}taxon '
      '${taxon.scientificName} (NCBI TaxID: ${taxon.taxId}), including its '
      'key characteristics, habitat/ecology, and biological significance.';
}

Uri buildGeminiUri() {
  return Uri.https('gemini.google.com', '/app');
}

Future<bool> openExternalUri(
  Uri uri, {
  Future<bool> Function(Uri uri)? launcher,
}) async {
  try {
    if (launcher != null) {
      return await launcher(uri);
    }
    return await launchUrl(uri, mode: LaunchMode.externalApplication);
  } catch (_) {
    return false;
  }
}

const Set<String> _italicizedBiologicalRanks = {
  'genus',
  'subgenus',
  'species',
  'subspecies',
  'varietas',
  'forma',
  'forma specialis',
};

bool isItalicizedBiologicalRank(String rank) {
  return _italicizedBiologicalRanks.contains(rank.trim().toLowerCase());
}

String? findPrimaryCommonName(List<TaxonName> names) {
  String? fallbackCommon;
  for (final name in names) {
    final nameClass = name.nameClass.trim().toLowerCase();
    final text = name.nameTxt.trim();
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

String formatLineageText(List<TaxonNode> lineage) {
  if (lineage.isEmpty) return '';
  final filtered = lineage.where((n) => n.taxId != 1).toList();
  final nodes = filtered.isNotEmpty ? filtered : lineage;
  return nodes.map((n) => n.scientificName).join('; ');
}

String buildShareTaxonText(TaxonDetails details) {
  final node = details.node;
  final commonName = findPrimaryCommonName(details.names);
  final lineageText = formatLineageText(details.lineage);
  final ncbiUri = buildNcbiTaxonomyUri(node.taxId);

  final header = commonName != null
      ? '${node.scientificName} ($commonName)'
      : node.scientificName;

  final lines = <String>[
    header,
    'Rank: ${node.rank} • NCBI TaxID: ${node.taxId}',
    if (lineageText.isNotEmpty) 'Lineage: $lineageText',
    '$ncbiUri',
  ];
  return lines.join('\n');
}
