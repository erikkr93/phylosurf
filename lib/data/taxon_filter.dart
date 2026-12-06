/// Returns `true` if [scientificName] represents a non-specific, provisional,
/// or unplaced taxon (e.g. `Candidatus`, `sp.`, `incertae sedis`,
/// `unclassified`, `uncultured`, `environmental samples`, `metagenome`).
bool isNonSpecificTaxonName(String scientificName) {
  final s = scientificName.trim().toLowerCase();
  if (s.isEmpty) return false;
  if (s.startsWith('candidatus ')) return true;
  if (s.contains(' sp.') || s.endsWith(' sp')) return true;
  if (s.contains('incertae sedis')) return true;
  if (s.startsWith('unclassified ')) return true;
  if (s.startsWith('uncultured ')) return true;
  if (s.contains('environmental samples')) return true;
  if (s == 'metagenome' || s.endsWith(' metagenome') || s == 'metagenomes') {
    return true;
  }
  if (s == 'other sequences') return true;
  return false;
}

/// Returns a SQL boolean expression matching non-specific taxa based on
/// [columnExpr] (e.g. `scientific_name` or `nd.scientific_name`).
String nonSpecificSqlMatchExpr(String columnExpr) {
  final col = 'LOWER($columnExpr)';
  return '''(
    $col LIKE 'candidatus %'
    OR $col LIKE '% sp.%'
    OR $col LIKE '% sp'
    OR $col LIKE '%incertae sedis%'
    OR $col LIKE 'unclassified %'
    OR $col LIKE 'uncultured %'
    OR $col LIKE '%environmental samples%'
    OR $col = 'metagenome'
    OR $col LIKE '% metagenome'
    OR $col = 'metagenomes'
    OR $col = 'other sequences'
  )''';
}

/// Returns a SQL `AND NOT (...)` clause excluding non-specific taxa based on
/// [columnExpr].
String nonSpecificSqlExclusionClause(String columnExpr) {
  return 'AND NOT ${nonSpecificSqlMatchExpr(columnExpr)}';
}

/// NCBI Taxonomy ranks strictly below `species`.
const Set<String> infraspecificRanks = {
  'subspecies',
  'strain',
  'serotype',
  'serogroup',
  'biotype',
  'forma',
  'forma specialis',
  'varietas',
  'subvariety',
  'isolate',
  'morph',
  'pathogroup',
  'genotype',
  'ecotype',
  'breed',
  'cultivar',
  'chemovar',
  'biovar',
  'serovar',
  'pathovar',
  'subform',
};

/// Returns `true` if [rank] is an explicit rank below `species`.
bool isInfraspecificRank(String rank) {
  return infraspecificRanks.contains(rank.trim().toLowerCase());
}

/// Returns a SQL `AND (...)` clause excluding explicit infraspecific ranks
/// based on [rankColExpr] (e.g. `rank` or `nd.rank`).
String infraspecificRankSqlExclusionClause(String rankColExpr) {
  final quoted = infraspecificRanks.map((r) => "'$r'").join(', ');
  return 'AND LOWER($rankColExpr) NOT IN ($quoted)';
}

/// Canonical top-to-bottom NCBI Taxonomy rank hierarchy (lower value = higher
/// up in the tree). Values are spaced by 10 so unranked (`clade` / `no rank`)
/// taxa can be placed cleanly between their nearest ranked ancestor and the
/// next rank down.
const Map<String, int> kTaxonomicRankOrder = {
  'root': 0,
  'cellular root': 10,
  'acellular root': 10,
  'superkingdom': 20,
  'domain': 20,
  'realm': 20,
  'subrealm': 30,
  'kingdom': 40,
  'subkingdom': 50,
  'superphylum': 60,
  'phylum': 70,
  'subphylum': 80,
  'infraphylum': 90,
  'superclass': 100,
  'class': 110,
  'subclass': 120,
  'infraclass': 130,
  'cohort': 140,
  'subcohort': 150,
  'superorder': 160,
  'order': 170,
  'suborder': 180,
  'infraorder': 190,
  'parvorder': 200,
  'superfamily': 210,
  'family': 220,
  'subfamily': 230,
  'tribe': 240,
  'subtribe': 250,
  'genus': 260,
  'subgenus': 270,
  'section': 280,
  'subsection': 290,
  'series': 300,
  'subseries': 310,
  'species group': 320,
  'species subgroup': 330,
  'species': 340,
  'forma specialis': 350,
  'subspecies': 360,
  'varietas': 370,
  'subvariety': 380,
  'forma': 390,
  'subform': 400,
  'serogroup': 410,
  'serotype': 420,
  'serovar': 420,
  'biotype': 430,
  'biovar': 430,
  'chemovar': 430,
  'pathogroup': 440,
  'pathovar': 440,
  'ecotype': 450,
  'genotype': 450,
  'morph': 450,
  'breed': 460,
  'cultivar': 460,
  'strain': 470,
  'isolate': 480,
};

/// Returns the canonical hierarchy position for an explicit NCBI [rank]
/// (lower = higher in the tree), or `null` for unranked nodes (`no rank`,
/// `clade`, or unknown strings).
int? taxonomicRankOrder(String rank) {
  return kTaxonomicRankOrder[rank.trim().toLowerCase()];
}

/// SQL `IN (...)` clause matching suprageneric ranks (above `genus`, plus
/// `clade`) for ensuring higher-level clades are never cut off by species-heavy
/// prefix scans.
String supragenericRankSqlInclusionClause(String rankColExpr) {
  const suprageneric = [
    'cellular root',
    'acellular root',
    'superkingdom',
    'domain',
    'realm',
    'subrealm',
    'kingdom',
    'subkingdom',
    'superphylum',
    'phylum',
    'subphylum',
    'infraphylum',
    'superclass',
    'class',
    'subclass',
    'infraclass',
    'cohort',
    'subcohort',
    'superorder',
    'order',
    'suborder',
    'infraorder',
    'parvorder',
    'superfamily',
    'family',
    'subfamily',
    'tribe',
    'subtribe',
    'clade',
  ];
  final quoted = suprageneric.map((r) => "'$r'").join(', ');
  return 'AND LOWER($rankColExpr) IN ($quoted)';
}

/// SQL `IN (...)` clause matching genus-level ranks (`genus`, `subgenus`).
String genusRankSqlInclusionClause(String rankColExpr) {
  return "AND LOWER($rankColExpr) IN ('genus', 'subgenus')";
}

