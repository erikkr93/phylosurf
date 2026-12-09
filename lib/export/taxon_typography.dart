import 'cladogram_models.dart';

/// Biological nomenclature typography formatter for scientific taxon names.
///
/// Follows ICZN / ICN / ICNP conventions:
/// - Italicizes valid Latin genus and species/infraspecific epithets
///   (e.g., *Escherichia coli*, *Salmonella enterica*).
/// - Keeps open-nomenclature qualifiers (`cf.`, `aff.`, `sp.`, `genomosp.`,
///   `complex`, `clade`, `group`, `nom. nud.`, `subsp.`, `var.`, `biovar`,
///   `serovar`, `str.`, `Candidatus`), strain codes (`SF-2015a`, `B43`, `K`,
///   `1`), and bracketed provisional genera (`[Enterobacter]`, `[Kluyvera]`)
///   in upright Roman font.
/// - For species inside polytypic genera, optionally softens the repeated
///   genus name to slate (`#64748B`) or abbreviates it (e.g., *E. cloacae*)
///   while keeping the species epithet in high-contrast dark charcoal
///   (`#1E293B`).
class TaxonTypography {
  const TaxonTypography._();

  static const int kCharcoalArgb = 0xFF1E293B;
  static const int kRepeatedGenusSlateArgb = 0xFF64748B;
  static const int kQualifierSlateArgb = 0xFF475569;

  /// Qualifiers that are always rendered upright Roman.
  static const Set<String> _kUprightQualifiers = {
    'cf.',
    'aff.',
    'sp.',
    'spp.',
    'subsp.',
    'ssp.',
    'var.',
    'f.',
    'forma',
    'genomosp.',
    'genomospecies',
    'biovar',
    'bv.',
    'serovar',
    'sv.',
    'pathovar',
    'pv.',
    'chemovar',
    'str.',
    'strain',
    'isolate',
    'complex',
    'clade',
    'group',
    'subgroup',
    'cluster',
    'lineage',
    'sensu',
    'lato',
    'stricto',
    'nom.',
    'nud.',
    'inval.',
    'corrig.',
    'ex',
    'et',
    'al.',
    'incertae',
    'sedis',
    'candidatus',
    'ca.',
    'ca',
    'unclassified',
    'uncultured',
    'endosymbiont',
    'symbiont',
    'bacterium',
    'bacteria',
    'sp',
    'cf',
  };

  /// Qualifiers after which ALL remaining tokens are non-Latin designations
  /// (e.g. `complex clade K`, `genomosp. 1`, `sp. B43`, `group 2`).
  static const Set<String> _kTerminalUprightTriggers = {
    'complex',
    'clade',
    'group',
    'subgroup',
    'cluster',
    'lineage',
    'genomosp.',
    'genomospecies',
    'sp.',
    'spp.',
    'str.',
    'strain',
    'isolate',
    'nom.',
  };

  /// Qualifiers that precede a valid Latin epithet (e.g. `cf. cloacae`,
  /// `subsp. enterica`, `var. alba`).
  static const Set<String> _kEpithetIntroducers = {
    'cf.',
    'aff.',
    'subsp.',
    'ssp.',
    'var.',
    'f.',
    'forma',
  };

  static final RegExp _kLatinWordPattern = RegExp(r'^[A-Za-z][a-z\-]{1,}$');
  static final RegExp _kCapitalizedLatinPattern =
      RegExp(r'^[A-Z][a-z\-]{1,}$');
  static final RegExp _kLowercaseEpithetPattern =
      RegExp(r'^[a-z][a-z\-]{1,}$');
  static final RegExp _kHasDigitOrUpperAfterFirst = RegExp(r'[0-9]|(?<=.)[A-Z]');

  static List<CladogramTextSpan> formatTaxonSpans({
    required String scientificName,
    required String rank,
    required bool italicizeEnabled,
    required int primaryColorArgb,
    required int repeatedGenusColorArgb,
    required int secondaryColorArgb,
    String? polytypicParentGenus,
    bool softenRepeatedGenus = true,
    bool abbreviateRepeatedGenus = false,
    String? suffixText,
  }) {
    return _formatTokens(
      scientificName: scientificName,
      rank: rank,
      italicizeEnabled: italicizeEnabled,
      primaryColorArgb: primaryColorArgb,
      repeatedGenusColorArgb: repeatedGenusColorArgb,
      uprightColorArgb: kQualifierSlateArgb,
      secondaryColorArgb: secondaryColorArgb,
      bold: false,
      polytypicParentGenus: polytypicParentGenus,
      softenRepeatedGenus: softenRepeatedGenus,
      abbreviateRepeatedGenus: abbreviateRepeatedGenus,
      suffixText: suffixText,
    );
  }

  /// Formats an internal clade label (e.g. genus, species group, family) with
  /// bold primary typography, italicizing valid Latin words when [rank] is
  /// at or below genus while keeping qualifiers, hybrid signs, codes, and
  /// bracketed provisional names upright bold.
  static List<CladogramTextSpan> formatInternalCladeSpans({
    required String scientificName,
    required String rank,
    required bool italicizeEnabled,
    required int primaryColorArgb,
    required int secondaryColorArgb,
    String? secondaryText,
  }) {
    return _formatTokens(
      scientificName: scientificName,
      rank: rank,
      italicizeEnabled: italicizeEnabled,
      primaryColorArgb: primaryColorArgb,
      repeatedGenusColorArgb: primaryColorArgb,
      uprightColorArgb: primaryColorArgb,
      secondaryColorArgb: secondaryColorArgb,
      bold: true,
      softenRepeatedGenus: false,
      abbreviateRepeatedGenus: false,
      suffixText: secondaryText,
    );
  }

  static List<CladogramTextSpan> _formatTokens({
    required String scientificName,
    required String rank,
    required bool italicizeEnabled,
    required int primaryColorArgb,
    required int repeatedGenusColorArgb,
    required int uprightColorArgb,
    required int secondaryColorArgb,
    required bool bold,
    String? polytypicParentGenus,
    required bool softenRepeatedGenus,
    required bool abbreviateRepeatedGenus,
    String? suffixText,
  }) {
    final trimmed = scientificName.trim();
    if (trimmed.isEmpty) {
      return [
        CladogramTextSpan(
          text: '',
          colorArgb: primaryColorArgb,
          bold: bold,
        ),
      ];
    }

    final shouldItalicizeTaxon = italicizeEnabled && shouldItalicizeRank(rank);
    final rawTokens = trimmed.split(RegExp(r'\s+'));
    final tokens = List<String>.from(rawTokens);

    // Check whether the leading token (or second token after `Candidatus`)
    // matches a polytypic parent genus so we can soften or abbreviate it.
    var matchedRepeatedGenus = false;
    var repeatedGenusIndex = -1;
    if (polytypicParentGenus != null && polytypicParentGenus.isNotEmpty) {
      final polyLower = polytypicParentGenus.toLowerCase();
      if (tokens.length >= 3 && tokens[0].toLowerCase() == 'candidatus') {
        final twoWord = '${tokens[0]} ${tokens[1]}'.toLowerCase();
        if (!_isBracketedOrParenthesized(tokens[1]) &&
            (twoWord == polyLower || tokens[1].toLowerCase() == polyLower)) {
          matchedRepeatedGenus = true;
          repeatedGenusIndex = 1;
          if (abbreviateRepeatedGenus && tokens[1].isNotEmpty) {
            tokens[0] = 'Ca.';
            tokens[1] = '${tokens[1][0]}.';
          }
        }
      } else if (tokens.length >= 2) {
        final firstToken = tokens.first;
        if (!_isBracketedOrParenthesized(firstToken) &&
            firstToken.toLowerCase() == polyLower) {
          matchedRepeatedGenus = true;
          repeatedGenusIndex = 0;
          if (abbreviateRepeatedGenus && firstToken.isNotEmpty) {
            tokens[0] = '${firstToken[0]}.';
          }
        }
      }
    }

    final rawSpans = <CladogramTextSpan>[];
    var inTerminalUprightTail = false;
    var expectingEpithet = false;
    var latinCount = 0;

    for (var i = 0; i < tokens.length; i++) {
      final token = tokens[i];
      final cleanLower = _stripOuterPunctuation(token).toLowerCase();
      final tokenLower = token.toLowerCase();
      final prefixSpace = i == 0 ? '' : ' ';

      // Detect provisional bracketed genera (`[Enterobacter]`) or
      // parenthesized annotations (`(nom. nud.)`, `(Enterobacter)`).
      final isBracketed = token.startsWith('[') ||
          token.endsWith(']') ||
          token.startsWith('(') ||
          token.endsWith(')') ||
          token.contains('/');

      final isQualifier = _kUprightQualifiers.contains(tokenLower) ||
          _kUprightQualifiers.contains(cleanLower);

      final isTrigger = _kTerminalUprightTriggers.contains(tokenLower) ||
          _kTerminalUprightTriggers.contains(cleanLower);

      final isIntroducer = _kEpithetIntroducers.contains(tokenLower) ||
          _kEpithetIntroducers.contains(cleanLower);

      final isCandidatusPrefix = tokens.length >= 2 &&
          (tokens[0].toLowerCase() == 'candidatus' ||
              tokens[0].toLowerCase() == 'ca.');

      final prevWasHybrid = i > 0 &&
          (tokens[i - 1] == '×' || tokens[i - 1].toLowerCase() == 'x');

      final isHybridSign = token == '×' ||
          (tokenLower == 'x' &&
              i + 1 < tokens.length &&
              _kLatinWordPattern.hasMatch(tokens[i + 1]));

      final isAbbreviatedGenus = matchedRepeatedGenus &&
          abbreviateRepeatedGenus &&
          i == repeatedGenusIndex;

      bool isItalic = false;
      int color = primaryColorArgb;

      if (!shouldItalicizeTaxon) {
        isItalic = false;
        color = primaryColorArgb;
      } else if (isAbbreviatedGenus) {
        isItalic = true;
        color = softenRepeatedGenus ? repeatedGenusColorArgb : primaryColorArgb;
        latinCount = 1;
      } else if (inTerminalUprightTail) {
        isItalic = false;
        color = uprightColorArgb;
      } else if (isBracketed) {
        isItalic = false;
        color = (i == 0 && softenRepeatedGenus)
            ? repeatedGenusColorArgb
            : uprightColorArgb;
      } else if (isQualifier) {
        isItalic = false;
        color = uprightColorArgb;
        if (isTrigger) {
          inTerminalUprightTail = true;
        } else if (isIntroducer) {
          expectingEpithet = true;
        }
      } else if (isHybridSign) {
        // Botanical hybrid symbol (`×` or standalone `x` before Latin word):
        // upright Roman without terminating Latin italics for the next word.
        isItalic = false;
        color = uprightColorArgb;
      } else if (_isCodeOrIdentifier(token)) {
        isItalic = false;
        color = uprightColorArgb;
        inTerminalUprightTail = true;
      } else {
        // Potential Latin genus or species/infraspecific epithet.
        final isCapitalizedLatin = _kCapitalizedLatinPattern.hasMatch(token);
        final isLowercaseEpithet = _kLowercaseEpithetPattern.hasMatch(token);
        final isValidLatinWord = _kLatinWordPattern.hasMatch(token);
        final isGenusSlot = (i == 0 && isValidLatinWord) ||
            (latinCount == 0 &&
                isCapitalizedLatin &&
                ((i == 1 && isCandidatusPrefix) || prevWasHybrid));

        if (isGenusSlot) {
          isItalic = true;
          // Apply uniform soft-slate genus + dark-charcoal epithet styling to
          // ALL binomial/trinomial species (both polytypic and singletons) so
          // singleton species match the exact visual weight of polytypic taxa.
          final hasFollowingTokens = i + 1 < tokens.length;
          color = (softenRepeatedGenus &&
                  (i == repeatedGenusIndex || hasFollowingTokens))
              ? repeatedGenusColorArgb
              : primaryColorArgb;
          latinCount = 1;
        } else if (isLowercaseEpithet &&
            (expectingEpithet ||
                (latinCount >= 1 && latinCount < 3) ||
                (i == 1 && latinCount == 0))) {
          isItalic = true;
          color = primaryColorArgb;
          latinCount++;
          expectingEpithet = false;
        } else {
          // Non-initial capitalized designation (serovar, author, strain code).
          isItalic = false;
          color = uprightColorArgb;
          inTerminalUprightTail = true;
        }
      }

      rawSpans.add(
        CladogramTextSpan(
          text: '$prefixSpace$token',
          colorArgb: color,
          italic: isItalic,
          bold: bold,
        ),
      );
    }

    if (suffixText != null && suffixText.isNotEmpty) {
      rawSpans.add(
        CladogramTextSpan(
          text: suffixText,
          colorArgb: secondaryColorArgb,
          italic: false,
          bold: false,
          fontSizeScale: 0.92,
        ),
      );
    }

    return _mergeAdjacentSpans(rawSpans);
  }

  static bool _isBracketedOrParenthesized(String token) {
    return token.startsWith('[') ||
        token.endsWith(']') ||
        token.startsWith('(') ||
        token.endsWith(')');
  }

  static String _stripOuterPunctuation(String token) {
    var s = token;
    while (s.isNotEmpty && '([{"\''.contains(s[0])) {
      s = s.substring(1);
    }
    while (s.isNotEmpty && ')]}"\',;:'.contains(s[s.length - 1])) {
      s = s.substring(0, s.length - 1);
    }
    return s;
  }

  static bool _isCodeOrIdentifier(String token) {
    if (token.length == 1) return true;
    if (_kHasDigitOrUpperAfterFirst.hasMatch(token)) return true;
    if (token == token.toUpperCase() && token != token.toLowerCase()) {
      return true;
    }
    return false;
  }

  static List<CladogramTextSpan> _mergeAdjacentSpans(
    List<CladogramTextSpan> spans,
  ) {
    if (spans.length <= 1) return spans;
    final merged = <CladogramTextSpan>[spans.first];
    for (var i = 1; i < spans.length; i++) {
      final prev = merged.last;
      final curr = spans[i];
      if (prev.colorArgb == curr.colorArgb &&
          prev.italic == curr.italic &&
          prev.bold == curr.bold &&
          (prev.fontSizeScale - curr.fontSizeScale).abs() < 1e-4) {
        merged[merged.length - 1] = CladogramTextSpan(
          text: '${prev.text}${curr.text}',
          colorArgb: prev.colorArgb,
          italic: prev.italic,
          bold: prev.bold,
          fontSizeScale: prev.fontSizeScale,
        );
      } else {
        merged.add(curr);
      }
    }
    return merged;
  }

  /// Estimates rendered width in PDF points for a list of [CladogramTextSpan]s.
  static double estimateSpansWidth(
    List<CladogramTextSpan> spans,
    double baseFontSize, {
    double safetyFactor = 1.0,
  }) {
    var total = 0.0;
    for (final span in spans) {
      final fs = baseFontSize * span.fontSizeScale;
      final factor = span.bold ? 0.60 : (span.italic ? 0.56 : 0.57);
      total += span.text.length * fs * factor;
    }
    return total * safetyFactor;
  }

  /// Concatenates span texts into a single plain string.
  static String plainTextOf(List<CladogramTextSpan> spans) {
    final buf = StringBuffer();
    for (final s in spans) {
      buf.write(s.text);
    }
    return buf.toString();
  }
}
