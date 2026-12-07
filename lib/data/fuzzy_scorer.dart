import 'dart:math' as math;

final RegExp _parenthesizedSubgenusPattern = RegExp(r'\([^)]*\)');
final RegExp _squareBracketsPattern = RegExp(r'[\[\]]');
final RegExp _whitespacePattern = RegExp(r'\s+');
final RegExp _wordSplitPattern = RegExp(r'[\s\-_()/]+');

/// Computes Optimal String Alignment (restricted Damerau-Levenshtein) distance.
int damerauLevenshtein(String a, String b) {
  final m = a.length;
  final n = b.length;
  if (m == 0) return n;
  if (n == 0) return m;

  var prevPrev = List<int>.filled(n + 1, 0);
  var prev = List<int>.generate(n + 1, (j) => j);
  var curr = List<int>.filled(n + 1, 0);

  for (var i = 1; i <= m; i++) {
    curr[0] = i;
    final ca = a.codeUnitAt(i - 1);
    for (var j = 1; j <= n; j++) {
      final cb = b.codeUnitAt(j - 1);
      final cost = ca == cb ? 0 : 1;
      var best = math.min(
        math.min(prev[j] + 1, curr[j - 1] + 1),
        prev[j - 1] + cost,
      );
      if (i > 1 &&
          j > 1 &&
          ca == b.codeUnitAt(j - 2) &&
          a.codeUnitAt(i - 2) == cb) {
        best = math.min(best, prevPrev[j - 2] + 1);
      }
      curr[j] = best;
    }
    final tmp = prevPrev;
    prevPrev = prev;
    prev = curr;
    curr = tmp;
  }

  return prev[n];
}

double _nameClassBoost(String nameClass) {
  return switch (nameClass) {
    'scientific name' => 0.12,
    'genbank common name' => 0.09,
    'common name' => 0.07,
    'blast name' => 0.05,
    'synonym' => 0.02,
    _ => 0.0,
  };
}

bool _isPrimaryNameClass(String nameClass) {
  return switch (nameClass) {
    'scientific name' ||
    'genbank common name' ||
    'common name' ||
    'blast name' ||
    'acronym' ||
    'genbank acronym' =>
      true,
    _ => false,
  };
}

bool _matchesSpeciesBinomialWord(
  String normalizedQuery,
  String normalizedCandidate,
) {
  if (normalizedQuery.contains(' ')) return false;
  // Strip parenthesized subgenus (e.g. "drosophila (sophophora) melanogaster")
  // and square brackets (e.g. "[candida] glabrata").
  final cleaned = normalizedCandidate
      .replaceAll(_parenthesizedSubgenusPattern, ' ')
      .replaceAll(_squareBracketsPattern, '')
      .trim();
  final latinWords = <String>[];
  for (final w in cleaned.split(_whitespacePattern)) {
    if (w.isEmpty || w == 'x' || w == '×') continue;
    latinWords.add(w);
  }
  if (latinWords.length != 2) return false;
  return latinWords[0] == normalizedQuery || latinWords[1] == normalizedQuery;
}

bool _matchesPrimaryCommonHeadNoun(
  String normalizedQuery,
  String normalizedCandidate,
) {
  final parts = normalizedCandidate.split(_whitespacePattern);
  return parts.length >= 2 && parts.last == normalizedQuery;
}

/// Scores a candidate [candidateName] against [query]. Higher is better.
///
/// Uses length-independent match tiers:
/// 1. Exact full-name match (`1.60 + boost`)
/// 2. Exact match to either of the two Latin words of a binomial `species`
///    scientific name (`1.44 + boost`) or head noun of a multi-word primary
///    common name (`1.36 + boost`)
/// 3. Primary-name prefix (`1.30 + boost`) — tied across suffix lengths so
///    taxonomic rank cleanly orders higher clades first (e.g., for "Enterobact":
///    order `Enterobacterales` -> family `Enterobacteriaceae` -> genus)
/// 4. Primary-name whole-word (`1.12`) -> word-prefix (`1.04`) -> substring (`0.96`)
/// 5. Typo-tolerant similarity on primary names (`sim * 0.88 + boost`) —
///    outranks non-exact matches on secondary alias classes (`equivalent name`,
///    `synonym`, `authority`, etc.) so misspelled NCBI `equivalent name`
///    entries never outrank a 1-letter typo of a canonical `scientific name`.
double scoreFuzzyMatch({
  required String query,
  required String candidateName,
  required String nameClass,
  String? rank,
}) {
  final q = query.trim().toLowerCase();
  final c = candidateName.trim().toLowerCase();
  if (q.isEmpty || c.isEmpty) return 0.0;

  final boost = _nameClassBoost(nameClass);
  final isPrimary = _isPrimaryNameClass(nameClass);

  // Tier 1A: Exact full-name match (1.60..1.72).
  if (q == c) {
    return 1.60 + boost;
  }

  // Tier 1B: Exact match to either of the two Latin names in a species
  // binomial (1.56 for scientific names), prioritized right below exact
  // full-name matches and ahead of partial-word prefix matches.
  if (rank != null &&
      rank.trim().toLowerCase() == 'species' &&
      nameClass == 'scientific name' &&
      _matchesSpeciesBinomialWord(q, c)) {
    return 1.44 + boost;
  }

  // Tier 1C: Exact match to the trailing head noun of a multi-word primary
  // common name (e.g. "cat" -> "domestic cat", "bear" -> "polar bear"),
  // prioritized ahead of partial-word Latin prefix matches ("Catocala ...").
  if ((nameClass == 'genbank common name' || nameClass == 'common name') &&
      q.length >= 3 &&
      !q.contains(' ') &&
      _matchesPrimaryCommonHeadNoun(q, c)) {
    return 1.36 + boost;
  }

  // Tier 2: Exact prefix match. Primary names score 1.30 + boost; secondary
  // alias classes (e.g. `equivalent name` misspellings / `synonym`s) score
  // below close typos on canonical scientific names.
  if (c.startsWith(q)) {
    if (isPrimary) {
      return 1.30 + boost;
    }
    return 0.80 + boost;
  }

  // Tier 3: Word-level and substring matches.
  final words = c.split(_wordSplitPattern);
  var exactWordMatch = false;
  var wordPrefixMatch = false;
  for (final w in words) {
    if (w.isEmpty) continue;
    if (w == q) {
      exactWordMatch = true;
      break;
    }
    if (w.startsWith(q)) {
      wordPrefixMatch = true;
    }
  }
  if (exactWordMatch) {
    return (isPrimary ? 1.12 : 0.72) + boost;
  }
  if (wordPrefixMatch) {
    return (isPrimary ? 1.04 : 0.68) + boost;
  }
  if (c.contains(q)) {
    return (isPrimary ? 0.96 : 0.64) + boost;
  }

  // Tier 4: Typo-tolerant Damerau-Levenshtein similarity (strictly below
  // substring matches of the same primary nameClass).
  var bestWordSim = 0.0;
  for (final w in words) {
    if (w.isEmpty) continue;
    final wDist = damerauLevenshtein(q, w);
    final wSim = 1.0 - (wDist / math.max(q.length, w.length));
    if (wSim > bestWordSim) bestWordSim = wSim;
  }

  final maxLen = math.max(q.length, c.length);
  final wordScaledSim = bestWordSim * 0.92;
  final double sim;
  if (maxLen > 0 && (math.min(q.length, c.length) / maxLen) <= wordScaledSim) {
    sim = wordScaledSim;
  } else {
    final dist = damerauLevenshtein(q, c);
    sim = math.max(1.0 - (dist / maxLen), wordScaledSim);
  }

  return sim * (isPrimary ? 0.88 : 0.60) + boost;
}
