// Pure-Dart Anglicized scientific name to KittenTTS IPA phonemizer.
//
// Converts NCBI taxonomy scientific names into IPA phoneme strings restricted
// to KittenTTS Nano's valid token vocabulary (`tokens.txt`).

/// Maximum rune length emitted for KittenTTS inference input.
const int kMaxKittenIpaRunes = 380;

/// Exact valid Unicode codepoints accepted by KittenTTS Nano (`tokens.txt`).
const Set<int> kKittenValidTokenCodepoints = {
  // ASCII punctuation and space: space ! " $ ' , . : ; ?
  0x0020, // ' '
  0x0021, // '!'
  0x0022, // '"'
  0x0024, // '$'
  0x0027, // "'"
  0x002C, // ','
  0x002E, // '.'
  0x003A, // ':'
  0x003B, // ';'
  0x003F, // '?'

  // ASCII uppercase A-Z
  0x0041, 0x0042, 0x0043, 0x0044, 0x0045, 0x0046, 0x0047, 0x0048, 0x0049,
  0x004A, 0x004B, 0x004C, 0x004D, 0x004E, 0x004F, 0x0050, 0x0051, 0x0052,
  0x0053, 0x0054, 0x0055, 0x0056, 0x0057, 0x0058, 0x0059, 0x005A,

  // ASCII lowercase a-z
  0x0061, 0x0062, 0x0063, 0x0064, 0x0065, 0x0066, 0x0067, 0x0068, 0x0069,
  0x006A, 0x006B, 0x006C, 0x006D, 0x006E, 0x006F, 0x0070, 0x0071, 0x0072,
  0x0073, 0x0074, 0x0075, 0x0076, 0x0077, 0x0078, 0x0079, 0x007A,

  // IPA symbols
  0x0251, // ɑ
  0x0250, // ɐ
  0x0252, // ɒ
  0x00E6, // æ
  0x0253, // ɓ
  0x0299, // ʙ
  0x03B2, // β
  0x0254, // ɔ
  0x0255, // ɕ
  0x00E7, // ç
  0x0257, // ɗ
  0x0256, // ɖ
  0x00F0, // ð
  0x02A4, // ʤ
  0x0259, // ə
  0x0258, // ɘ
  0x025A, // ɚ
  0x025B, // ɛ
  0x025C, // ɜ
  0x025D, // ɝ
  0x025E, // ɞ
  0x025F, // ɟ
  0x0284, // ʄ
  0x0261, // ɡ
  0x0260, // ɠ
  0x0262, // ɢ
  0x029B, // ʛ
  0x0266, // ɦ
  0x0267, // ɧ
  0x0127, // ħ
  0x0265, // ɥ
  0x029C, // ʜ
  0x0268, // ɨ
  0x026A, // ɪ
  0x029D, // ʝ
  0x026D, // ɭ
  0x026C, // ɬ
  0x026B, // ɫ
  0x026E, // ɮ
  0x029F, // ʟ
  0x0271, // ɱ
  0x026F, // ɯ
  0x0270, // ɰ
  0x014B, // ŋ
  0x0273, // ɳ
  0x0272, // ɲ
  0x0274, // ɴ
  0x00F8, // ø
  0x0275, // ɵ
  0x0278, // ɸ
  0x03B8, // θ
  0x0153, // œ
  0x0276, // ɶ
  0x0298, // ʘ
  0x0279, // ɹ
  0x027A, // ɺ
  0x027E, // ɾ
  0x027B, // ɻ
  0x0280, // ʀ
  0x0281, // ʁ
  0x027D, // ɽ
  0x0282, // ʂ
  0x0283, // ʃ
  0x0288, // ʈ
  0x02A7, // ʧ
  0x0289, // ʉ
  0x028A, // ʊ
  0x028B, // ʋ
  0x2C71, // ⱱ
  0x028C, // ʌ
  0x0263, // ɣ
  0x0264, // ɤ
  0x028D, // ʍ
  0x03C7, // χ
  0x028E, // ʎ
  0x028F, // ʏ
  0x0291, // ʑ
  0x0290, // ʐ
  0x0292, // ʒ
  0x0294, // ʔ
  0x02A1, // ʡ
  0x0295, // ʕ
  0x02A2, // ʢ
  0x01C0, // ǀ
  0x01C1, // ǁ
  0x01C2, // ǂ
  0x01C3, // ǃ
  0x02C8, // ˈ
  0x02CC, // ˌ
  0x02D0, // ː
  0x02D1, // ˑ
  0x02BC, // ʼ
  0x02B4, // ʴ
  0x02B0, // ʰ
  0x02B1, // ʱ
  0x02B2, // ʲ
  0x02B7, // ʷ
  0x02E0, // ˠ
  0x02E4, // ˤ
  0x02DE, // ˞
  0x2193, // ↓
  0x2191, // ↑
  0x2192, // →
  0x2197, // ↗
  0x2198, // ↘
  0x0329, // ̩
  0x1D7B, // ᵻ
};

/// Converts an NCBI scientific name into a KittenTTS-compatible Anglicized IPA
/// string.
///
/// The returned string is trimmed, contains strictly codepoints in
/// [kKittenValidTokenCodepoints], is at most 380 runes long (truncated cleanly
/// at a word boundary when possible), and returns `''` for blank or
/// unpronounceable input.
String phonemizeScientificNameToKittenIpa(String scientificName) {
  var cleaned = scientificName
      .replaceAll(_nonSpokenPunctuationPattern, '')
      .replaceAll(_whitespacePattern, ' ')
      .trim();

  if (cleaned.isEmpty) {
    return '';
  }

  final preFold = cleaned;
  cleaned = _foldLatinDiacritics(cleaned);

  var needsWhitespaceCollapse = !identical(cleaned, preFold);
  if (cleaned.contains('.')) {
    for (final rule in _periodAbbreviationRules) {
      cleaned = cleaned.replaceAll(rule.pattern, rule.replacement);
    }
    needsWhitespaceCollapse = true;
  }
  if (cleaned.contains('×')) {
    cleaned = cleaned.replaceAll(_hybridSignPattern, ' x ');
    needsWhitespaceCollapse = true;
  }

  if (needsWhitespaceCollapse) {
    cleaned = cleaned.replaceAll(_whitespacePattern, ' ').trim();
  }

  if (cleaned.isEmpty) {
    return '';
  }

  final ipaWords = <String>[];
  for (final rawToken in cleaned.split(' ')) {
    final subTokens = rawToken
        .split(_nonAlphanumericPattern)
        .where((segment) => segment.isNotEmpty);
    for (final segment in subTokens) {
      final phonemized = _phonemizeSegment(segment);
      if (phonemized.isNotEmpty) {
        ipaWords.addAll(phonemized);
      }
    }
  }

  if (ipaWords.isEmpty) {
    return '';
  }

  return _assembleAndFilter(ipaWords);
}

/// Converts an NCBI scientific name into KittenTTS IPA Unicode codepoints.
List<int> phonemizeScientificNameToKittenCodepoints(String scientificName) {
  return phonemizeScientificNameToKittenIpa(scientificName).runes.toList();
}

/// Ensures [codepoints] ends with sentence-final punctuation (`.`, token `4`)
/// so StyleTTS2/KittenTTS models close the utterance cleanly without abrupt
/// end-of-sequence pops.
///
/// Returns an empty list for empty/unpronounceable input, preserves existing
/// valid terminal punctuation (`.`, `!`, `?`), strips trailing ellipses (`…`),
/// spaces, and orphaned stress marks (`ˈ`, `ˌ`), and enforces
/// [kMaxKittenIpaRunes].
List<int> withKittenTerminalPunctuation(List<int> codepoints) {
  if (codepoints.isEmpty) {
    return const <int>[];
  }
  const period = 0x002E; // '.'
  const terminalPunctuation = <int>{
    0x002E, // '.'
    0x0021, // '!'
    0x003F, // '?'
  };

  var end = codepoints.length;
  while (end > 0 && _isTrailingIgnorableOrEllipsis(codepoints[end - 1])) {
    end--;
  }
  if (end == 0) {
    return const <int>[];
  }

  var punct = period;
  var bodyEnd = end;
  if (terminalPunctuation.contains(codepoints[end - 1])) {
    punct = codepoints[end - 1];
    bodyEnd = end - 1;
    while (bodyEnd > 0 &&
        (terminalPunctuation.contains(codepoints[bodyEnd - 1]) ||
            _isTrailingIgnorableOrEllipsis(codepoints[bodyEnd - 1]))) {
      bodyEnd--;
    }
  }

  if (bodyEnd > kMaxKittenIpaRunes - 1) {
    bodyEnd = kMaxKittenIpaRunes - 1;
  }

  while (bodyEnd > 0 &&
      _isTrailingInvalidBeforePunctuation(codepoints[bodyEnd - 1])) {
    bodyEnd--;
  }
  if (bodyEnd == 0) {
    return const <int>[];
  }

  final out = List<int>.filled(bodyEnd + 1, period, growable: false);
  for (var i = 0; i < bodyEnd; i++) {
    out[i] = codepoints[i];
  }
  out[bodyEnd] = punct;
  return out;
}

bool _isTrailingIgnorableOrEllipsis(int rune) {
  return rune == 0x0020 || // ' '
      rune == 0x0009 || // '\t'
      rune == 0x000A || // '\n'
      rune == 0x000D || // '\r'
      rune == 0x2026; // '…'
}

bool _isTrailingInvalidBeforePunctuation(int rune) {
  return _isTrailingIgnorableOrEllipsis(rune) ||
      rune == 0x02C8 || // 'ˈ'
      rune == 0x02CC || // 'ˌ'
      rune == 0x002E || // '.'
      rune == 0x0021 || // '!'
      rune == 0x003F; // '?'
}

/// Returns `true` when the `ch` digraph at [chIndex] in [lowerWord] belongs to
/// a modern English or geographic eponym/toponym where `/tʃ/` ("ch" as in
/// *cheese*) is standard rather than Classical Greek `χ` (`/k/`).
bool isEnglishAffricateChAt(String lowerWord, int chIndex) {
  if (chIndex < 0 || chIndex + 2 > lowerWord.length) {
    return false;
  }
  if (lowerWord.codeUnitAt(chIndex) != 0x63 || // 'c'
      lowerWord.codeUnitAt(chIndex + 1) != 0x68) {
    return false;
  }

  // `tch` (e.g. fletcheri, mitchellii) is always /tʃ/.
  if (chIndex > 0 && lowerWord.codeUnitAt(chIndex - 1) == 0x74) {
    return true;
  }

  final tail = lowerWord.substring(chIndex);

  // English-only vowel/glide digraphs after `ch` never occur in Greek `χ` roots.
  for (final pattern in _nonGreekChTails) {
    if (tail.startsWith(pattern)) {
      return true;
    }
  }

  // Word-initial English eponyms and geographic stems (kept anchored at 0 so
  // Greek medial/final roots like `echin-` and `-chus` remain /k/).
  if (chIndex == 0) {
    for (final prefix in _nonGreekInitialChPrefixes) {
      if (tail.startsWith(prefix)) {
        return true;
      }
    }
  }

  // Specific medial/compound English and geographic stems.
  if (chIndex >= 4 && lowerWord.startsWith('church', chIndex - 4)) {
    return true;
  }
  if (chIndex >= 4 && lowerWord.startsWith('chinchill', chIndex - 4)) {
    return true;
  }
  if (chIndex >= 2 && lowerWord.startsWith('richard', chIndex - 2)) {
    return true;
  }
  if (chIndex >= 4 && lowerWord.startsWith('blanch', chIndex - 4)) {
    return true;
  }
  if (chIndex >= 3 && lowerWord.startsWith('manchur', chIndex - 3)) {
    return true;
  }
  if (chIndex >= 2 && lowerWord.startsWith('sichuan', chIndex - 2)) {
    return true;
  }
  if (chIndex >= 2 && lowerWord.startsWith('incheon', chIndex - 2)) {
    return true;
  }

  return false;
}

const List<String> _nonGreekChTails = [
  'chee',
  'choo',
  'chew',
  'chow',
  'chang',
  'chez',
];

const List<String> _nonGreekInitialChPrefixes = [
  'chu',
  'chap',
  'chamb',
  'chandl',
  'charl',
  'chase',
  'chat',
  'chav',
  'chey',
  'chib',
  'chih',
  'child',
  'chin',
  'chilen',
  'chiap',
  'chish',
  'choco',
  'choi',
  'chong',
  'cheng',
  'cheni',
];

List<String> _phonemizeSegment(String segment) {
  final hasDigit = _digitPattern.hasMatch(segment);
  if (hasDigit) {
    return _spellAlphanumericCode(segment);
  }

  final lower = segment.toLowerCase();
  if (lower.length == 1) {
    final letterIpa = _letterNameIpa[lower];
    return letterIpa == null ? const [] : [letterIpa];
  }

  final known = _knownWordIpa[lower];
  if (known != null) {
    return [known];
  }

  if (!_hasAsciiVowel(lower)) {
    return _spellAlphanumericCode(lower);
  }

  final generated = _phonemizeLatinateWord(lower);
  return generated.isEmpty ? const [] : [generated];
}

bool _hasAsciiVowel(String lower) {
  for (var i = 0; i < lower.length; i++) {
    switch (lower.codeUnitAt(i)) {
      case 0x61: // 'a'
      case 0x65: // 'e'
      case 0x69: // 'i'
      case 0x6F: // 'o'
      case 0x75: // 'u'
      case 0x79: // 'y'
        return true;
    }
  }
  return false;
}

List<String> _spellAlphanumericCode(String code) {
  final result = <String>[];
  final lower = code.toLowerCase();
  for (var i = 0; i < lower.length; i++) {
    final ch = lower[i];
    final digitIpa = _digitIpa[ch];
    if (digitIpa != null) {
      result.add(digitIpa);
      continue;
    }
    final letterIpa = _letterNameIpa[ch];
    if (letterIpa != null) {
      result.add(letterIpa);
    }
  }
  return result;
}

String _assembleAndFilter(List<String> words) {
  final kept = <String>[];
  var runeCount = 0;

  for (final rawWord in words) {
    final filtered = _filterValidRunes(rawWord).trim();
    if (filtered.isEmpty) {
      continue;
    }

    final wordRunes = filtered.runes.length;
    if (kept.isEmpty) {
      if (wordRunes <= kMaxKittenIpaRunes) {
        kept.add(filtered);
        runeCount = wordRunes;
      } else {
        final truncatedRunes = filtered.runes.take(kMaxKittenIpaRunes).toList();
        while (truncatedRunes.isNotEmpty &&
            (truncatedRunes.last == 0x02C8 ||
                truncatedRunes.last == 0x02CC ||
                truncatedRunes.last == 0x0020)) {
          truncatedRunes.removeLast();
        }
        final truncated = String.fromCharCodes(truncatedRunes).trim();
        if (truncated.isNotEmpty) {
          kept.add(truncated);
        }
        break;
      }
    } else {
      final candidateLength = runeCount + 1 + wordRunes;
      if (candidateLength > kMaxKittenIpaRunes) {
        break;
      }
      kept.add(filtered);
      runeCount = candidateLength;
    }
  }

  return kept.join(' ').trim();
}

/// Replaces untrained IPA affricate ligatures (`ʧ` U+02A7, `ʤ` U+02A4) with the
/// two-character `espeak-ng` sequences (`tʃ`, `dʒ`) that KittenTTS was trained on.
String normalizeKittenIpaAffricates(String ipa) {
  return ipa.replaceAll('ʧ', 'tʃ').replaceAll('ʤ', 'dʒ');
}

String _filterValidRunes(String input) {
  final normalized = normalizeKittenIpaAffricates(input);
  final buffer = StringBuffer();
  for (final rune in normalized.runes) {
    if (kKittenValidTokenCodepoints.contains(rune)) {
      buffer.writeCharCode(rune);
    }
  }
  return buffer.toString();
}

String _foldLatinDiacritics(String input) {
  var hasNonAscii = false;
  for (var i = 0; i < input.length; i++) {
    if (input.codeUnitAt(i) >= 0x80) {
      hasNonAscii = true;
      break;
    }
  }
  if (!hasNonAscii) {
    return input;
  }

  final buffer = StringBuffer();
  for (final rune in input.runes) {
    if (_isCombiningDiacriticalMark(rune)) {
      continue;
    }
    final replacement = _diacriticFoldMap[rune];
    if (replacement != null) {
      buffer.write(replacement);
    } else {
      buffer.writeCharCode(rune);
    }
  }
  return buffer.toString();
}

bool _isCombiningDiacriticalMark(int rune) {
  return (rune >= 0x0300 && rune <= 0x036F) ||
      (rune >= 0x1AB0 && rune <= 0x1AFF) ||
      (rune >= 0x1DC0 && rune <= 0x1DFF) ||
      (rune >= 0xFE20 && rune <= 0xFE2F);
}

/// 2-pass stress-aware Anglicized scientific-Latin/Greek G2P converter.
///
/// Pass 1 segments the word into optional combining prefix, stem phoneme slots,
/// and taxonomic suffix / final Latin ending, then computes primary (`ˈ`) and
/// rhythmic secondary (`ˌ`) stress.
///
/// Pass 2 realizes each abstract stem vowel (`a/e/i/o/u/y`) conditioned on its
/// assigned stress level, open vs. closed syllable weight, hiatus context, and
/// distance from word end.
String _phonemizeLatinateWord(String lowerWord) {
  var word = lowerWord;

  // 1. Match longest-first Anglicized taxonomic suffix.
  var stemLength = word.length;
  _SuffixIpaRule? matchedSuffix;
  for (final rule in _taxonomicSuffixRules) {
    if (word.length >= rule.minWordLength && word.endsWith(rule.suffix)) {
      matchedSuffix = rule;
      stemLength = word.length - rule.suffix.length;
      break;
    }
  }

  // 2. If no taxonomic suffix matched, check Anglicized final-syllable endings.
  _EndingIpaRule? matchedEnding;
  if (matchedSuffix == null) {
    for (final rule in _finalEndingRules) {
      if (word.length >= rule.minWordLength && word.endsWith(rule.ending)) {
        if (rule.ending == 'e' &&
            (word.endsWith('oe') ||
                word.endsWith('ee') ||
                word == 'cheese')) {
          continue;
        }
        matchedEnding = rule;
        stemLength = word.length - rule.ending.length;
        break;
      }
    }
  }

  // 3. Match a Greek/Latin combining prefix when it fits cleanly inside the
  //    stem (filling the stem before a suffix, leaving >= 1 consonant before a
  //    final ending like Rhizopus/Pteropus, or leaving >= 2 stem characters).
  _PrefixIpaRule? matchedPrefix;
  var stemStart = 0;
  for (final rule in _combiningPrefixRules) {
    if (!word.startsWith(rule.prefix)) {
      continue;
    }
    final remainingStem = stemLength - rule.prefix.length;
    final exactBeforeSuffix = remainingStem == 0 && matchedSuffix != null;
    final hasEndingAfterPrefix = remainingStem >= 1 && matchedEnding != null;
    if (exactBeforeSuffix || hasEndingAfterPrefix || remainingStem >= 2) {
      matchedPrefix = rule;
      stemStart = rule.prefix.length;
      break;
    }
  }

  // 4. If no combining prefix matched, simplify silent leading Greek clusters
  //    and initial x -> z.
  if (matchedPrefix == null) {
    for (final rule in _leadingClusterRules) {
      final match = rule.pattern.firstMatch(word);
      if (match != null && match.end <= stemLength) {
        final delta = match.end - rule.replacement.length;
        word = word.replaceRange(match.start, match.end, rule.replacement);
        stemLength -= delta;
        break;
      }
    }
  }

  // 5. Pass 1: Build abstract token list (prefix + stem + optional ending).
  final tokens = <_PhonemeToken>[];
  if (matchedPrefix != null) {
    final prefixTokens = matchedPrefix.tokens;
    if (prefixTokens.isNotEmpty &&
        prefixTokens.last.vowelKind == _VowelKind.linkingO &&
        _isFollowedByConsonantPlusHiatus(
          word,
          matchedPrefix.prefix.length - 1,
        )) {
      tokens.addAll(prefixTokens.sublist(0, prefixTokens.length - 1));
      tokens.add(const _PhonemeToken.fixedVowel('oʊ'));
    } else {
      tokens.addAll(prefixTokens);
    }
  }

  if (stemStart < stemLength) {
    tokens.addAll(
      _convertStemToTokens(
        word,
        stemStart,
        stemLength,
        matchedSuffix: matchedSuffix,
        matchedEnding: matchedEnding,
      ),
    );
  }

  if (matchedEnding != null) {
    tokens.addAll(matchedEnding.tokens);
  }

  // 6. Compute primary and rhythmic secondary stress across the full word.
  final suffixSyllables = matchedSuffix?.syllableCount ?? 0;
  final stressMap = _assignStress(
    tokens,
    matchedSuffix: matchedSuffix,
    suffixSyllables: suffixSyllables,
  );

  // 7. Pass 2: Realize abstract vowels using stress and syllable position.
  final vowelIndices = <int>[];
  for (var idx = 0; idx < tokens.length; idx++) {
    if (tokens[idx].isVowel) {
      vowelIndices.add(idx);
    }
  }
  final totalSyllables = vowelIndices.length + suffixSyllables;
  final vowelRankByTokenIndex = <int, int>{};
  for (var rank = 0; rank < vowelIndices.length; rank++) {
    vowelRankByTokenIndex[vowelIndices[rank]] = rank;
  }

  final buffer = StringBuffer();
  for (var idx = 0; idx < tokens.length; idx++) {
    final token = tokens[idx];
    final stress = stressMap[idx] ?? _StressLevel.none;
    if (!token.isVowel) {
      buffer.write(token.ipa);
      continue;
    }

    final syllableRank = vowelRankByTokenIndex[idx]!;
    final syllablesFromEnd = totalSyllables - 1 - syllableRank;
    final realized = _realizeVowelToken(
      token,
      stress: stress,
      syllableRank: syllableRank,
      syllablesFromEnd: syllablesFromEnd,
      totalSyllables: totalSyllables,
    );

    if (stress == _StressLevel.primary) {
      buffer.write('ˈ');
    } else if (stress == _StressLevel.secondary) {
      buffer.write('ˌ');
    }
    buffer.write(realized);
  }

  if (matchedSuffix != null) {
    buffer.write(matchedSuffix.ipa);
  }

  return buffer.toString();
}

List<_PhonemeToken> _convertStemToTokens(
  String fullWord,
  int startOffset,
  int stemLength, {
  _SuffixIpaRule? matchedSuffix,
  _EndingIpaRule? matchedEnding,
}) {
  final tokens = <_PhonemeToken>[];
  var i = startOffset;

  while (i < stemLength) {
    final remaining = stemLength - i;
    final ch = fullWord[i];

    // Word-initial y + vowel acts as consonant /j/ (e.g. Yersinia, Yucca).
    if (i == 0 &&
        ch == 'y' &&
        i + 1 < fullWord.length &&
        _isVowelChar(fullWord[i + 1])) {
      tokens.add(const _PhonemeToken.consonant('j'));
      i += 1;
      continue;
    }

    // Intervocalic y before a/o/u acts as consonant /j/ (e.g. hayashii,
    // kobayashii, miyazaki, koyamai, papaya).
    if (i > 0 &&
        ch == 'y' &&
        _isVowelChar(fullWord[i - 1]) &&
        i + 1 < fullWord.length &&
        (fullWord[i + 1] == 'a' ||
            fullWord[i + 1] == 'o' ||
            fullWord[i + 1] == 'u')) {
      tokens.add(const _PhonemeToken.consonant('j'));
      i += 1;
      continue;
    }

    // English eponym stem `cheese-` / `chees-` (e.g. cheesemanii, cheesmaniae)
    // retains /tʃ/, long /iː/, voiced /z/, and silent `e`.
    if (i == 0 && remaining >= 6 && fullWord.startsWith('cheese', i)) {
      tokens.add(const _PhonemeToken.consonant('tʃ'));
      tokens.add(const _PhonemeToken.fixedVowel('iː', isHeavy: true));
      tokens.add(const _PhonemeToken.consonant('z'));
      i += 6;
      continue;
    }
    if (i == 0 && remaining >= 5 && fullWord.startsWith('chees', i)) {
      tokens.add(const _PhonemeToken.consonant('tʃ'));
      tokens.add(const _PhonemeToken.fixedVowel('iː', isHeavy: true));
      tokens.add(const _PhonemeToken.consonant('z'));
      i += 5;
      continue;
    }

    // 4- and 5-character German affricate clusters (`dtsch`, `tsch`)
    if (remaining >= 5 && fullWord.startsWith('dtsch', i)) {
      tokens.add(const _PhonemeToken.consonant('tʃ'));
      i += 5;
      continue;
    }
    if (remaining >= 4 && fullWord.startsWith('tsch', i)) {
      tokens.add(const _PhonemeToken.consonant('tʃ'));
      i += 4;
      continue;
    }

    // 3-character clusters
    if (remaining >= 3) {
      final tri = fullWord.substring(i, i + 3);
      if (tri == 'ngu' &&
          i + 3 < fullWord.length &&
          _isNonUVowelChar(fullWord[i + 3])) {
        tokens.add(const _PhonemeToken.consonant('ŋɡw'));
        i += 3;
        continue;
      }
      if (tri == 'sch') {
        tokens.add(
          _PhonemeToken.consonant(
            _isGermanShContext(fullWord, i) ? 'ʃ' : 'sk',
          ),
        );
        i += 3;
        continue;
      }
      if (tri == 'aer') {
        tokens.add(const _PhonemeToken.fixedVowel('ɛə', isHeavy: true));
        tokens.add(const _PhonemeToken.consonant('ɹ'));
        i += 3;
        continue;
      }
      if (tri == 'tch') {
        tokens.add(const _PhonemeToken.consonant('tʃ'));
        i += 3;
        continue;
      }
      // French `eau` -> /oʊ/ (e.g. beaumontii, rousseaui, moreaui).
      if (tri == 'eau') {
        tokens.add(const _PhonemeToken.fixedVowel('oʊ', isHeavy: true));
        i += 3;
        continue;
      }
      // German umlaut `aeu` -> /ɔɪ/ (e.g. Gaeumannomyces; -aeus splits -us).
      if (tri == 'aeu') {
        tokens.add(const _PhonemeToken.fixedVowel('ɔɪ', isHeavy: true));
        i += 3;
        continue;
      }
      // English `igh` before t or stem end -> /aɪ/ (wrightii, knightii, wightii).
      if (tri == 'igh' &&
          (i + 3 >= stemLength || fullWord[i + 3] == 't')) {
        tokens.add(const _PhonemeToken.fixedVowel('aɪ', isHeavy: true));
        i += 3;
        continue;
      }
      // Latin `-aica/-aicus/-aicum` splits hiatus `a-i` (pyrenaica, judaica).
      if (tri == 'aic' &&
          i + 3 < fullWord.length &&
          (fullWord[i + 3] == 'a' || fullWord[i + 3] == 'u')) {
        tokens.add(const _PhonemeToken.fixedVowel('eɪ', isHeavy: true));
        tokens.add(const _PhonemeToken.fixedVowel('ɪ'));
        tokens.add(const _PhonemeToken.consonant('k'));
        i += 3;
        continue;
      }
    }

    // 2-character clusters
    if (remaining >= 2) {
      final di = fullWord.substring(i, i + 2);

      // Labiovelar gu + vowel vs silent-u gu + e/i (guineensis, rodriguezii)
      // and German guenth- (where `g` + German `ue` -> /ɡuː/).
      if (di == 'gu' &&
          i + 2 < fullWord.length &&
          _isNonUVowelChar(fullWord[i + 2]) &&
          !fullWord.startsWith('guenth', i)) {
        final nextChar = fullWord[i + 2];
        if ((nextChar == 'e' || nextChar == 'i') &&
            _isSilentUGuContext(fullWord, i)) {
          tokens.add(const _PhonemeToken.consonant('ɡ'));
        } else {
          tokens.add(const _PhonemeToken.consonant('ɡw'));
        }
        i += 2;
        continue;
      }

      // Consonant digraphs
      if (di == 'ch') {
        tokens.add(
          _PhonemeToken.consonant(
            isEnglishAffricateChAt(fullWord, i) ? 'tʃ' : 'k',
          ),
        );
        i += 2;
        continue;
      }
      if (di == 'ph') {
        tokens.add(const _PhonemeToken.consonant('f'));
        i += 2;
        continue;
      }
      if (di == 'th') {
        final isThai = i == 0 && fullWord.startsWith('thailand');
        tokens.add(_PhonemeToken.consonant(isThai ? 't' : 'θ'));
        i += 2;
        continue;
      }
      if (di == 'rh') {
        tokens.add(const _PhonemeToken.consonant('ɹ'));
        i += 2;
        continue;
      }
      if (di == 'sh') {
        tokens.add(const _PhonemeToken.consonant('ʃ'));
        i += 2;
        continue;
      }
      if (di == 'qu') {
        tokens.add(const _PhonemeToken.consonant('kw'));
        i += 2;
        continue;
      }
      if (di == 'ck') {
        tokens.add(const _PhonemeToken.consonant('k'));
        i += 2;
        continue;
      }
      if (di == 'gh') {
        tokens.add(const _PhonemeToken.consonant('ɡ'));
        i += 2;
        continue;
      }
      if (di == 'wh') {
        tokens.add(const _PhonemeToken.consonant('w'));
        i += 2;
        continue;
      }
      if (di == 'wr' && fullWord.startsWith('wright', i)) {
        tokens.add(const _PhonemeToken.consonant('ɹ'));
        i += 2;
        continue;
      }
      if (di == 'dt') {
        tokens.add(const _PhonemeToken.consonant('t'));
        i += 2;
        continue;
      }
      if (di == 'tz') {
        tokens.add(const _PhonemeToken.consonant('ts'));
        i += 2;
        continue;
      }
      if (di == 'zh') {
        tokens.add(const _PhonemeToken.consonant('dʒ'));
        i += 2;
        continue;
      }
      if (di == 'gg' && _isFrontVowelAt(fullWord, i + 2)) {
        tokens.add(const _PhonemeToken.consonant('ɡ'));
        i += 2;
        continue;
      }
      if (di == 'ng') {
        if (_isEponymNgContext(
          fullWord,
          i,
          stemLength,
          matchedSuffix: matchedSuffix,
          matchedEnding: matchedEnding,
        )) {
          tokens.add(const _PhonemeToken.consonant('ŋ'));
        } else if (_isFrontVowelAt(fullWord, i + 2)) {
          tokens.add(const _PhonemeToken.consonant('ndʒ'));
        } else {
          tokens.add(const _PhonemeToken.consonant('ŋɡ'));
        }
        i += 2;
        continue;
      }
      if (di == 'sc' && _isSofteningContextAt(fullWord, i + 2)) {
        tokens.add(const _PhonemeToken.consonant('s'));
        i += 2;
        continue;
      }
      if (di == 'cc' && _isSofteningContextAt(fullWord, i + 2)) {
        tokens.add(const _PhonemeToken.consonant('ks'));
        i += 2;
        continue;
      }

      // Vowel digraphs & diphthongs
      if (di == 'aa') {
        tokens.add(const _PhonemeToken.fixedVowel('ɑː', isHeavy: true));
        i += 2;
        continue;
      }
      if (di == 'ii') {
        tokens.add(const _PhonemeToken.fixedVowel('iː', isHeavy: true));
        i += 2;
        continue;
      }
      if (di == 'ae' && !fullWord.startsWith('ll', i + 2)) {
        tokens.add(const _PhonemeToken.fixedVowel('iː', isHeavy: true));
        i += 2;
        continue;
      }
      if (di == 'oe' && !(i > 0 && fullWord.startsWith('poet', i - 1))) {
        final isFinalInWord = (i + 2) >= fullWord.length;
        final isGermanOe =
            fullWord.startsWith('h', i + 2) || _isGermanOeStem(fullWord, i);
        tokens.add(
          _PhonemeToken.fixedVowel(
            (isFinalInWord || isGermanOe) ? 'oʊ' : 'iː',
            isHeavy: true,
          ),
        );
        i += 2;
        continue;
      }
      if (di == 'ue' && _isGermanUeStem(fullWord, i)) {
        tokens.add(const _PhonemeToken.fixedVowel('uː', isHeavy: true));
        i += 2;
        continue;
      }
      if (di == 'au') {
        tokens.add(const _PhonemeToken.fixedVowel('ɔː', isHeavy: true));
        i += 2;
        continue;
      }
      if (di == 'eu') {
        final prevIsLiquidOrS =
            tokens.isNotEmpty &&
            (tokens.last.ipa.endsWith('s') ||
                tokens.last.ipa.endsWith('ɹ') ||
                tokens.last.ipa.endsWith('l'));
        tokens.add(
          _PhonemeToken.fixedVowel(
            prevIsLiquidOrS ? 'uː' : 'juː',
            isHeavy: true,
          ),
        );
        i += 2;
        continue;
      }
      if (di == 'ou') {
        tokens.add(const _PhonemeToken.fixedVowel('uː', isHeavy: true));
        i += 2;
        continue;
      }
      if (di == 'oi') {
        tokens.add(const _PhonemeToken.fixedVowel('ɔɪ', isHeavy: true));
        i += 2;
        continue;
      }
      if (di == 'ei' && !(i >= 3 && fullWord.startsWith('osteichthy', i - 3))) {
        tokens.add(const _PhonemeToken.fixedVowel('aɪ', isHeavy: true));
        i += 2;
        continue;
      }
      if (di == 'ee') {
        tokens.add(const _PhonemeToken.fixedVowel('iː', isHeavy: true));
        i += 2;
        continue;
      }
      if (di == 'oo') {
        if (i == 0) {
          // Greek word-initial oo- (`Oomycota`, `Oogonium`) is two syllables.
          tokens.add(const _PhonemeToken.fixedVowel('oʊ', isHeavy: true));
          tokens.add(const _PhonemeToken.fixedVowel('oʊ'));
        } else {
          tokens.add(const _PhonemeToken.fixedVowel('uː', isHeavy: true));
        }
        i += 2;
        continue;
      }
      if (di == 'ai') {
        tokens.add(
          _PhonemeToken.fixedVowel(
            _isAiDiphthongLongI(fullWord, i) ? 'aɪ' : 'eɪ',
            isHeavy: true,
          ),
        );
        i += 2;
        continue;
      }
      if (di == 'ay' &&
          !(i + 2 < fullWord.length &&
              (fullWord[i + 2] == 'a' ||
                  fullWord[i + 2] == 'o' ||
                  fullWord[i + 2] == 'u'))) {
        tokens.add(const _PhonemeToken.fixedVowel('eɪ', isHeavy: true));
        i += 2;
        continue;
      }
      if (di == 'ey') {
        final isUnstressedFinalEyI =
            i + 2 == stemLength && matchedEnding?.ending == 'i' && i >= 3;
        tokens.add(
          isUnstressedFinalEyI
              ? const _PhonemeToken.fixedVowel('i')
              : const _PhonemeToken.fixedVowel('eɪ', isHeavy: true),
        );
        i += 2;
        continue;
      }
      if (di == 'aw') {
        final atEponymEnd =
            i + 2 == stemLength &&
            (matchedSuffix?.suffix == 'ii' || matchedEnding?.ending == 'i');
        final beforeConsonantOrEnd =
            i + 2 >= fullWord.length || !_isVowelChar(fullWord[i + 2]);
        if (atEponymEnd || beforeConsonantOrEnd) {
          tokens.add(const _PhonemeToken.fixedVowel('ɔː', isHeavy: true));
          i += 2;
          continue;
        }
      }
      if (di == 'ow') {
        if (i + 2 == stemLength &&
            (matchedSuffix?.suffix == 'ii' || matchedEnding?.ending == 'i')) {
          tokens.add(const _PhonemeToken.fixedVowel('oʊ', isHeavy: true));
          i += 2;
          continue;
        }
        if (i + 2 < fullWord.length && !_isVowelChar(fullWord[i + 2])) {
          tokens.add(const _PhonemeToken.fixedVowel('aʊ', isHeavy: true));
          i += 2;
          continue;
        }
      }
    }

    // Collapse doubled consonants inside the stem (and across the stem/suffix
    // boundary when the suffix begins with the same consonant).
    if (!_isVowelChar(ch)) {
      final doubledInsideStem = i + 1 < stemLength && fullWord[i + 1] == ch;
      final doubledAtSuffixBoundary =
          i + 1 == stemLength &&
          matchedSuffix != null &&
          matchedSuffix.suffix.startsWith(ch) &&
          matchedSuffix.ipa.startsWith(_expectedConsonantStart(ch));
      if (doubledInsideStem || doubledAtSuffixBoundary) {
        i += 1;
        continue;
      }
    }

    // Single vowels: emit abstract vowel slots to be realized after stress.
    if (_isVowelChar(ch)) {
      final isClosed = _isClosedSyllableAfter(fullWord, i);
      final followedByClosedR = _isFollowedByClosedR(fullWord, i);
      final followedByVowel =
          (i + 1) < fullWord.length && _isVowelChar(fullWord[i + 1]);
      final followedBySingleRAndFrontVowel =
          _isFollowedBySingleRAndFrontVowel(fullWord, i);
      final followedBySingleRAndVowel =
          _isFollowedBySingleRAndVowel(fullWord, i);
      final followedByCPlusHiatus = _isFollowedByConsonantPlusHiatus(
        fullWord,
        i,
      );
      final beforeStOrSp =
          ch == 'o' &&
          i >= 2 &&
          (fullWord.startsWith('st', i + 1) ||
              fullWord.startsWith('sp', i + 1));

      final _VowelKind kind;
      switch (ch) {
        case 'a':
          kind = _VowelKind.a;
        case 'e':
          kind = _VowelKind.e;
        case 'i':
          kind = _VowelKind.i;
        case 'o':
          kind = _VowelKind.o;
        case 'u':
          kind = _VowelKind.u;
        case 'y':
          kind = _VowelKind.y;
        default:
          kind = _VowelKind.fixed;
      }

      tokens.add(
        _PhonemeToken.dynamicVowel(
          kind: kind,
          isHeavy: isClosed || followedByClosedR,
          isClosed: isClosed,
          isFollowedByClosedR: followedByClosedR,
          isFollowedByVowel: followedByVowel,
          isFollowedBySingleRAndFrontVowel: followedBySingleRAndFrontVowel,
          isFollowedBySingleRAndVowel: followedBySingleRAndVowel,
          isFollowedByCPlusHiatus: followedByCPlusHiatus,
          isBeforeStOrSp: beforeStOrSp,
          charIndex: i,
          isStemEnd: i == stemLength - 1,
        ),
      );
      i += 1;
      continue;
    }

    // Single consonants
    switch (ch) {
      case 'c':
        final soft = _isSofteningContextAt(fullWord, i + 1);
        tokens.add(_PhonemeToken.consonant(soft ? 's' : 'k'));
      case 'g':
        final hardSuffixG =
            (i + 1 == stemLength &&
                (matchedSuffix?.suffix == 'ensis' ||
                    matchedSuffix?.suffix == 'ense')) ||
            (i + 1 == stemLength &&
                matchedSuffix?.suffix == 'ii' &&
                !_isGreekPterygii(fullWord, i)) ||
            _isGermanHardGeContext(fullWord, i);
        final soft =
            !hardSuffixG &&
            _isSofteningContextAt(fullWord, i + 1) &&
            !fullWord.startsWith('gaeumann', i);
        tokens.add(_PhonemeToken.consonant(soft ? 'dʒ' : 'ɡ'));
      case 'h':
        // `h` not followed by a vowel is silent (e.g. Dahlia, Ehrlichia,
        // johnsonii, ehrenbergii, boehmii, kuehnii).
        if (i + 1 < fullWord.length && _isVowelChar(fullWord[i + 1])) {
          tokens.add(const _PhonemeToken.consonant('h'));
        }
      case 'x':
        tokens.add(const _PhonemeToken.consonant('ks'));
      case 'r':
        tokens.add(const _PhonemeToken.consonant('ɹ'));
      case 'j':
        tokens.add(const _PhonemeToken.consonant('dʒ'));
      case 'q':
        tokens.add(const _PhonemeToken.consonant('k'));
      case 'b':
      case 'd':
      case 'f':
      case 'k':
      case 'l':
      case 'm':
      case 'n':
      case 'p':
      case 's':
      case 't':
      case 'v':
      case 'w':
      case 'z':
        tokens.add(_PhonemeToken.consonant(ch));
    }

    i += 1;
  }

  return tokens;
}

bool _isGermanShContext(String fullWord, int schIndex) {
  // Greek `ischn-` (Ischnura, Ischnochiton) stays /sk/.
  if (schIndex > 0 && fullWord.startsWith('ischn', schIndex - 1)) {
    return false;
  }
  final after = schIndex + 3;
  if (after >= fullWord.length) {
    return true;
  }
  final next = fullWord[after];
  if (!_isVowelChar(next)) {
    return true;
  }
  if (schIndex == 0 && next == 'u') {
    return true;
  }
  if (fullWord.startsWith('ae', after) ||
      fullWord.startsWith('ii', after) ||
      fullWord.startsWith('er', after) ||
      fullWord.substring(after) == 'i') {
    return true;
  }
  return false;
}

bool _isSilentUGuContext(String fullWord, int guIndex) {
  if (fullWord.startsWith('guine', guIndex) ||
      fullWord.startsWith('guerr', guIndex) ||
      fullWord.startsWith('guev', guIndex) ||
      fullWord.startsWith('guill', guIndex) ||
      fullWord.startsWith('guian', guIndex)) {
    return true;
  }
  if (guIndex >= 2 && fullWord.startsWith('migue', guIndex - 2)) {
    return true;
  }
  if (guIndex >= 1 && fullWord.startsWith('iguez', guIndex - 1)) {
    return true;
  }
  if (guIndex >= 5 && fullWord.startsWith('portugue', guIndex - 5)) {
    return true;
  }
  return false;
}

bool _isEponymNgContext(
  String fullWord,
  int ngIndex,
  int stemLength, {
  _SuffixIpaRule? matchedSuffix,
  _EndingIpaRule? matchedEnding,
}) {
  final after = ngIndex + 2;
  if (after == stemLength) {
    final suffix = matchedSuffix?.suffix;
    if (suffix == 'ii' ||
        suffix == 'ensis' ||
        suffix == 'ense' ||
        suffix == 'ana' ||
        suffix == 'anus' ||
        suffix == 'anum') {
      return true;
    }
    if (matchedEnding?.ending == 'i') {
      return true;
    }
  }
  if (fullWord.startsWith('iae', after) ||
      fullWord.startsWith('iana', after) ||
      fullWord.startsWith('ianus', after) ||
      fullWord.startsWith('ianum', after) ||
      (ngIndex >= 2 && fullWord.startsWith('kingia', ngIndex - 2))) {
    return true;
  }
  return false;
}

bool _isGreekPterygii(String fullWord, int gIndex) {
  return gIndex >= 5 && fullWord.startsWith('pteryg', gIndex - 5);
}

bool _isGermanHardGeContext(String fullWord, int gIndex) {
  return (gIndex >= 4 && fullWord.startsWith('krueger', gIndex - 4)) ||
      (gIndex >= 3 && fullWord.startsWith('jaeger', gIndex - 3)) ||
      (gIndex >= 4 && fullWord.startsWith('buerger', gIndex - 4)) ||
      (gIndex >= 3 && fullWord.startsWith('berger', gIndex - 3)) ||
      (gIndex >= 5 && fullWord.startsWith('schlegel', gIndex - 5)) ||
      (gIndex >= 3 && fullWord.startsWith('jorgensen', gIndex - 3));
}

bool _isGermanUeStem(String fullWord, int ueIndex) {
  const stems = [
    'muell',
    'krueg',
    'kuehn',
    'guenth',
    'buerg',
    'ruepp',
    'tuebing',
    'wuerzb',
    'nuernb',
    'zuerich',
    'schuel',
    'buechn',
    'duesseld',
    'luebeck',
    'brueck',
    'gruen',
    'muehl',
    'schuett',
  ];
  for (final stem in stems) {
    final offset = stem.indexOf('ue');
    if (ueIndex >= offset && fullWord.startsWith(stem, ueIndex - offset)) {
      return true;
    }
  }
  return false;
}

bool _isGermanOeStem(String fullWord, int oeIndex) {
  const stems = [
    'koenig',
    'schroed',
    'schroet',
    'moell',
    'roem',
    'goeth',
    'boettg',
    'oersted',
    'loew',
  ];
  for (final stem in stems) {
    final offset = stem.indexOf('oe');
    if (oeIndex >= offset && fullWord.startsWith(stem, oeIndex - offset)) {
      return true;
    }
  }
  return false;
}

bool _isAiDiphthongLongI(String fullWord, int aiIndex) {
  const stems = [
    'taiwan',
    'thailand',
    'baikal',
    'hawai',
    'shanghai',
    'qinghai',
    'hainan',
    'hokkaido',
    'saito',
    'nairobi',
    'zaire',
    'kaiser',
    'maier',
    'ailur',
    'aizo',
    'saimir',
  ];
  for (final stem in stems) {
    final offset = stem.indexOf('ai');
    if (aiIndex >= offset && fullWord.startsWith(stem, aiIndex - offset)) {
      return true;
    }
  }
  return false;
}

String _expectedConsonantStart(String ch) {
  switch (ch) {
    case 'r':
      return 'ɹ';
    case 'g':
      return 'ɡ';
    case 'c':
      return 'k';
    default:
      return ch;
  }
}

Map<int, _StressLevel> _assignStress(
  List<_PhonemeToken> tokens, {
  required _SuffixIpaRule? matchedSuffix,
  required int suffixSyllables,
}) {
  final result = <int, _StressLevel>{};
  final vowelIndices = <int>[];
  for (var idx = 0; idx < tokens.length; idx++) {
    if (tokens[idx].isVowel) {
      vowelIndices.add(idx);
    }
  }

  if (vowelIndices.isEmpty) {
    return result;
  }

  final suffixHasStress =
      matchedSuffix != null && matchedSuffix.ipa.contains('ˈ');
  int primarySyllableRank;

  if (suffixHasStress) {
    primarySyllableRank =
        vowelIndices.length + matchedSuffix.primarySyllableOffset;
  } else {
    final int targetRank;
    if (matchedSuffix != null && matchedSuffix.stressLastStemVowel) {
      targetRank = vowelIndices.length - 1;
    } else if (vowelIndices.length <= 2) {
      targetRank = 0;
    } else {
      final penultRank = vowelIndices.length - 2;
      final antepenultRank = vowelIndices.length - 3;
      targetRank = tokens[vowelIndices[penultRank]].isHeavy
          ? penultRank
          : antepenultRank;
    }
    primarySyllableRank = targetRank;
    result[vowelIndices[targetRank]] = _StressLevel.primary;
  }

  // Rhythmic secondary stress (`ˌ`) for long compounds (>= 2 syllables before
  // the primary stress, keeping a clear unstressed buffer syllable between
  // secondary and primary stress).
  final totalSyllables = vowelIndices.length + suffixSyllables;
  if (primarySyllableRank >= 2 && totalSyllables >= 4) {
    final firstVowelTokenIdx = vowelIndices[0];
    final firstHasOnset = firstVowelTokenIdx > 0;
    final firstIsHeavy = tokens[firstVowelTokenIdx].isHeavy;

    int? secondaryRank;
    if (primarySyllableRank == 2) {
      if (firstHasOnset) {
        secondaryRank = 0;
      }
    } else {
      // For >= 3 syllables before primary stress, prefer syllable 0 unless
      // syllable 0 is a light vowel-initial syllable (e.g. a-ra-bi-DOP-sis),
      // in which case syllable 1 gives a cleaner rhythmic anchor.
      if (firstHasOnset || firstIsHeavy) {
        secondaryRank = 0;
      } else if (primarySyllableRank >= 3 && 1 <= primarySyllableRank - 2) {
        secondaryRank = 1;
      } else {
        secondaryRank = 0;
      }
    }

    if (secondaryRank != null &&
        secondaryRank < vowelIndices.length &&
        secondaryRank <= primarySyllableRank - 2) {
      result[vowelIndices[secondaryRank]] = _StressLevel.secondary;
    }
  }

  return result;
}

String _realizeVowelToken(
  _PhonemeToken token, {
  required _StressLevel stress,
  required int syllableRank,
  required int syllablesFromEnd,
  required int totalSyllables,
}) {
  if (token.vowelKind == _VowelKind.fixed) {
    return token.ipa;
  }
  if (token.vowelKind == _VowelKind.linkingO) {
    return stress == _StressLevel.primary && syllablesFromEnd >= 2
        ? 'ɑː'
        : 'oʊ';
  }

  // R-colored closed syllables (ar, er, ir, or, ur, yr before consonant or end).
  if (token.isFollowedByClosedR) {
    switch (token.vowelKind) {
      case _VowelKind.a:
        return 'ɑː';
      case _VowelKind.o:
        return 'ɔː';
      case _VowelKind.e:
      case _VowelKind.i:
      case _VowelKind.u:
      case _VowelKind.y:
        return 'ɜː';
      case _VowelKind.linkingO:
        return 'ɔː';
      case _VowelKind.fixed:
        return token.ipa;
    }
  }

  final isStressed = stress != _StressLevel.none;
  final isPenult = syllablesFromEnd == 1;

  if (isStressed) {
    if (token.isClosed) {
      switch (token.vowelKind) {
        case _VowelKind.a:
          return 'æ';
        case _VowelKind.e:
          return 'ɛ';
        case _VowelKind.i:
          return 'ɪ';
        case _VowelKind.o:
          return 'ɑː';
        case _VowelKind.u:
          return 'ʌ';
        case _VowelKind.y:
          return 'ɪ';
        case _VowelKind.linkingO:
          return 'ɑː';
        case _VowelKind.fixed:
          return token.ipa;
      }
    }

    // Stressed open syllable: Anglicized traditional rules.
    // Open penult (e.g. Pinus, Ficus, Solanum, Beta) and vowels immediately
    // before single consonant + hiatus (-ia/-ium/-ius/-io, e.g. Magnolia,
    // Geranium) take long/tense vowels; antepenult non-hiatus takes short
    // vowels for a/e/i/o/y while u stays long.
    final useLong = isPenult || token.isFollowedByCPlusHiatus;

    switch (token.vowelKind) {
      case _VowelKind.a:
        if (token.isFollowedBySingleRAndVowel && useLong) {
          return 'ɛ';
        }
        return useLong ? 'eɪ' : 'æ';
      case _VowelKind.e:
        if (token.isFollowedByVowel) {
          return 'i';
        }
        if (token.isFollowedBySingleRAndFrontVowel) {
          return 'ɪ';
        }
        if (token.isFollowedBySingleRAndVowel) {
          return 'ɛ';
        }
        return useLong ? 'iː' : 'ɛ';
      case _VowelKind.i:
        if (token.isFollowedByVowel) {
          return 'i';
        }
        // In Anglicized Latin, stressed `i` before `-ia/-ium/-ius` stays
        // short /ɪ/ (e.g. Delphinium, Yersinia, Pteridium), while an open
        // penult takes /aɪ/ (e.g. Pinus, Ficus, Vitis, Piper).
        return isPenult ? 'aɪ' : 'ɪ';
      case _VowelKind.o:
        return useLong ? 'oʊ' : 'ɑː';
      case _VowelKind.u:
        return 'uː';
      case _VowelKind.y:
        if (isPenult || token.charIndex <= 2 || token.isStemEnd) {
          return 'aɪ';
        }
        return 'ɪ';
      case _VowelKind.linkingO:
        return syllablesFromEnd >= 2 ? 'ɑː' : 'oʊ';
      case _VowelKind.fixed:
        return token.ipa;
    }
  }

  // Unstressed vowels: reduce open vowels for natural rhythmic flow while
  // keeping closed and hiatus vowels clear.
  switch (token.vowelKind) {
    case _VowelKind.a:
      return token.isClosed ? 'æ' : 'ə';
    case _VowelKind.e:
      if (token.isFollowedByVowel) {
        return 'i';
      }
      return token.isClosed ? 'ɛ' : 'ɪ';
    case _VowelKind.i:
      if (token.isFollowedByVowel) {
        return 'i';
      }
      return 'ɪ';
    case _VowelKind.o:
      if (token.isClosed && !token.isBeforeStOrSp) {
        return 'ɑː';
      }
      return 'oʊ';
    case _VowelKind.u:
      if (token.isClosed) {
        return 'ʌ';
      }
      return (totalSyllables >= 3 && syllablesFromEnd > 0) ? 'ʊ' : 'uː';
    case _VowelKind.y:
      if (token.isClosed) {
        return 'ɪ';
      }
      if (token.charIndex <= 2 && syllableRank == 0) {
        return 'aɪ';
      }
      return 'ɪ';
    case _VowelKind.linkingO:
      return 'oʊ';
    case _VowelKind.fixed:
      return token.ipa;
  }
}

bool _isVowelChar(String ch) {
  return ch == 'a' ||
      ch == 'e' ||
      ch == 'i' ||
      ch == 'o' ||
      ch == 'u' ||
      ch == 'y';
}

bool _isNonUVowelChar(String ch) {
  return ch == 'a' || ch == 'e' || ch == 'i' || ch == 'o';
}

bool _isFrontVowelAt(String word, int index) {
  if (index >= word.length) {
    return false;
  }
  final next = word[index];
  return next == 'e' || next == 'i' || next == 'y';
}

bool _isSofteningContextAt(String word, int index) {
  if (index >= word.length) {
    return false;
  }
  final next = word[index];
  if (next == 'e' || next == 'i' || next == 'y') {
    return true;
  }
  if (index + 1 < word.length) {
    final pair = word.substring(index, index + 2);
    if (pair == 'ae' || pair == 'oe') {
      return true;
    }
  }
  return false;
}

bool _isFollowedByClosedR(String word, int vowelIndex) {
  final rIdx = vowelIndex + 1;
  if (rIdx >= word.length || word[rIdx] != 'r') {
    return false;
  }
  if (rIdx + 1 >= word.length) {
    return true;
  }
  final afterR = word[rIdx + 1];
  // Greek `rh` + vowel is a single onset /ɹ/ (Oncorhynchus, Bradyrhizobium).
  if (afterR == 'h' &&
      rIdx + 2 < word.length &&
      _isVowelChar(word[rIdx + 2])) {
    return false;
  }
  // Double `rr` (or `rrh`) before a vowel is an intervocalic geminate, not an
  // R-colored coda (terrestris, Antirrhinum, pulcherrima, harrisii, Yarrowia).
  if (afterR == 'r') {
    var afterRR = rIdx + 2;
    if (afterRR < word.length && word[afterRR] == 'h') {
      afterRR += 1;
    }
    if (afterRR < word.length && _isVowelChar(word[afterRR])) {
      return false;
    }
  }
  return !_isVowelChar(afterR);
}

bool _isFollowedBySingleRAndVowel(String word, int vowelIndex) {
  final rIdx = vowelIndex + 1;
  if (rIdx + 1 >= word.length || word[rIdx] != 'r') {
    return false;
  }
  return _isVowelChar(word[rIdx + 1]);
}

bool _isFollowedBySingleRAndFrontVowel(String word, int vowelIndex) {
  final rIdx = vowelIndex + 1;
  if (rIdx + 1 >= word.length || word[rIdx] != 'r') {
    return false;
  }
  final next = word[rIdx + 1];
  return next == 'i' || next == 'y';
}

/// Returns true when the vowel at [vowelIndex] is followed by a single
/// consonant unit and then an `i`/`e` + vowel hiatus (e.g. `-ia`, `-ium`,
/// `-ius`, `-io`, `-ea`, `-eum` as in *Magnolia*, *Geranium*, *Trifolium*).
bool _isFollowedByConsonantPlusHiatus(String word, int vowelIndex) {
  var cursor = vowelIndex + 1;
  if (cursor >= word.length || _isVowelChar(word[cursor])) {
    return false;
  }
  // Consume exactly one consonant unit (allowing digraphs like ph, th, ch, rh).
  if (cursor + 1 < word.length) {
    final pair = word.substring(cursor, cursor + 2);
    if (pair == 'ch' ||
        pair == 'ph' ||
        pair == 'th' ||
        pair == 'sh' ||
        pair == 'rh' ||
        pair == 'qu') {
      cursor += 2;
    } else {
      cursor += 1;
    }
  } else {
    cursor += 1;
  }

  if (cursor + 1 >= word.length) {
    return false;
  }
  final hiatusFirst = word[cursor];
  final hiatusSecond = word[cursor + 1];
  return (hiatusFirst == 'i' || hiatusFirst == 'e') &&
      _isVowelChar(hiatusSecond) &&
      hiatusSecond != hiatusFirst;
}

bool _isClosedSyllableAfter(String word, int vowelIndex) {
  var cursor = vowelIndex + 1;
  if (cursor >= word.length) {
    return false;
  }
  if (_isVowelChar(word[cursor])) {
    return false;
  }

  // Count effective consonant units before the next vowel.
  var units = 0;
  final start = cursor;
  while (cursor < word.length && !_isVowelChar(word[cursor])) {
    if (cursor + 1 < word.length) {
      final pair = word.substring(cursor, cursor + 2);
      if (pair == 'ch' ||
          pair == 'ph' ||
          pair == 'th' ||
          pair == 'sh' ||
          pair == 'rh' ||
          pair == 'qu') {
        units += 1;
        cursor += 2;
        continue;
      }
    }
    if (word[cursor] == 'x') {
      units += 2;
    } else {
      units += 1;
    }
    cursor += 1;
  }

  // Word-final consonant(s) close the syllable.
  if (cursor >= word.length) {
    return units >= 1;
  }

  // Classic muta cum liquida (pl, br, tr, dr, cr, gr, fr, pr, cl, gl, fl, bl)
  // and 3-char Greek digraph+liquid clusters (chr, phr, thr, chl, phl) can
  // start the next syllable as an onset cluster, keeping this syllable open.
  if (units == 2) {
    final cluster = word.substring(start, cursor);
    if (_onsetClusters.contains(cluster)) {
      return false;
    }
  }

  return units >= 2;
}

enum _StressLevel { none, secondary, primary }

enum _VowelKind { a, e, i, o, u, y, linkingO, fixed }

class _PhonemeToken {
  const _PhonemeToken.consonant(this.ipa)
    : isVowel = false,
      isHeavy = false,
      vowelKind = _VowelKind.fixed,
      isClosed = false,
      isFollowedByClosedR = false,
      isFollowedByVowel = false,
      isFollowedBySingleRAndFrontVowel = false,
      isFollowedBySingleRAndVowel = false,
      isFollowedByCPlusHiatus = false,
      isBeforeStOrSp = false,
      charIndex = 0,
      isStemEnd = false;

  const _PhonemeToken.fixedVowel(this.ipa, {this.isHeavy = false})
    : isVowel = true,
      vowelKind = _VowelKind.fixed,
      isClosed = false,
      isFollowedByClosedR = false,
      isFollowedByVowel = false,
      isFollowedBySingleRAndFrontVowel = false,
      isFollowedBySingleRAndVowel = false,
      isFollowedByCPlusHiatus = false,
      isBeforeStOrSp = false,
      charIndex = 0,
      isStemEnd = false;

  /// Greek combining linking vowel `-o-`: realizes as `/oʊ/` unstressed and
  /// short `/ɑː/` when carrying antepenultimate primary stress (Diplodocus,
  /// Trichophyton, Phytophthora, Sulfolobus, Palaeognathae).
  const _PhonemeToken.linkingO()
    : ipa = '',
      isVowel = true,
      isHeavy = false,
      vowelKind = _VowelKind.linkingO,
      isClosed = false,
      isFollowedByClosedR = false,
      isFollowedByVowel = false,
      isFollowedBySingleRAndFrontVowel = false,
      isFollowedBySingleRAndVowel = false,
      isFollowedByCPlusHiatus = false,
      isBeforeStOrSp = false,
      charIndex = 0,
      isStemEnd = false;

  const _PhonemeToken.dynamicVowel({
    required _VowelKind kind,
    required this.isHeavy,
    required this.isClosed,
    required this.isFollowedByClosedR,
    required this.isFollowedByVowel,
    required this.isFollowedBySingleRAndFrontVowel,
    required this.isFollowedBySingleRAndVowel,
    required this.isFollowedByCPlusHiatus,
    required this.isBeforeStOrSp,
    required this.charIndex,
    required this.isStemEnd,
  }) : ipa = '',
       isVowel = true,
       vowelKind = kind;

  final String ipa;
  final bool isVowel;
  final bool isHeavy;
  final _VowelKind vowelKind;
  final bool isClosed;
  final bool isFollowedByClosedR;
  final bool isFollowedByVowel;
  final bool isFollowedBySingleRAndFrontVowel;
  final bool isFollowedBySingleRAndVowel;
  final bool isFollowedByCPlusHiatus;
  final bool isBeforeStOrSp;
  final int charIndex;
  final bool isStemEnd;
}

class _RegexRule {
  const _RegexRule(this.pattern, this.replacement);

  final RegExp pattern;
  final String replacement;
}

class _PrefixIpaRule {
  const _PrefixIpaRule(this.prefix, this.tokens);

  final String prefix;
  final List<_PhonemeToken> tokens;
}

class _SuffixIpaRule {
  const _SuffixIpaRule({
    required this.suffix,
    required this.minWordLength,
    required this.ipa,
    required this.syllableCount,
    this.primarySyllableOffset = 0,
    this.stressLastStemVowel = false,
  });

  final String suffix;
  final int minWordLength;
  final String ipa;
  final int syllableCount;

  /// Zero-based syllable index within this suffix carrying `ˈ` (when present).
  final int primarySyllableOffset;
  final bool stressLastStemVowel;
}

class _EndingIpaRule {
  const _EndingIpaRule({
    required this.ending,
    required this.minWordLength,
    required this.tokens,
  });

  final String ending;
  final int minWordLength;
  final List<_PhonemeToken> tokens;
}

final RegExp _nonSpokenPunctuationPattern = RegExp(r'''[\[\]'"‘’“”]''');
final RegExp _whitespacePattern = RegExp(r'\s+');
final RegExp _nonAlphanumericPattern = RegExp(r'[^A-Za-z0-9]+');
final RegExp _digitPattern = RegExp(r'[0-9]');

const Set<String> _onsetClusters = {
  'bl',
  'br',
  'cl',
  'cr',
  'dr',
  'fl',
  'fr',
  'gl',
  'gr',
  'pl',
  'pr',
  'tr',
  // 3-character Greek digraph + liquid onset clusters
  'chl',
  'chr',
  'phl',
  'phr',
  'thr',
};

final RegExp _hybridSignPattern = RegExp(r'(?:^|\s)×(?=\s|$)');

final List<_RegexRule> _periodAbbreviationRules = [
  _RegexRule(
    RegExp(r'(?<![\w.])f\.\s*sp\.(?!\w)', caseSensitive: false),
    'forma specialis',
  ),
  _RegexRule(
    RegExp(r'(?<![\w.])sp\.\s*nov\.(?!\w)', caseSensitive: false),
    'species nova',
  ),
  _RegexRule(
    RegExp(r'(?<![\w.])gen\.\s*nov\.(?!\w)', caseSensitive: false),
    'genus novum',
  ),
  _RegexRule(
    RegExp(r'(?<![\w.])nothosubsp\.(?!\w)', caseSensitive: false),
    'nothosubspecies',
  ),
  _RegexRule(
    RegExp(r'(?<![\w.])nothovar\.(?!\w)', caseSensitive: false),
    'nothovariety',
  ),
  _RegexRule(
    RegExp(r'(?<![\w.])(?:subsp|ssp)\.(?!\w)', caseSensitive: false),
    'subspecies',
  ),
  _RegexRule(
    RegExp(r'(?<![\w.])subgen\.(?!\w)', caseSensitive: false),
    'subgenus',
  ),
  _RegexRule(
    RegExp(r'(?<![\w.])subfam\.(?!\w)', caseSensitive: false),
    'subfamily',
  ),
  _RegexRule(
    RegExp(r'(?<![\w.])var\.(?!\w)', caseSensitive: false),
    'variety',
  ),
  _RegexRule(
    RegExp(r'(?<![\w.])f\.(?!\w)', caseSensitive: false),
    'forma',
  ),
  _RegexRule(
    RegExp(r'(?<![\w.])spp?\.(?!\w)', caseSensitive: false),
    'species',
  ),
  _RegexRule(
    RegExp(r'(?<![\w.])aff\.(?!\w)', caseSensitive: false),
    'affinis',
  ),
  _RegexRule(
    RegExp(r'(?<![\w.])cf\.(?!\w)', caseSensitive: false),
    'confer',
  ),
  _RegexRule(
    RegExp(r'(?<![\w.])ser\.(?!\w)', caseSensitive: false),
    'series',
  ),
  _RegexRule(
    RegExp(r'(?<![\w.])str\.(?!\w)', caseSensitive: false),
    'strain',
  ),
  _RegexRule(
    RegExp(r'(?<![\w.])pv\.(?!\w)', caseSensitive: false),
    'pathovar',
  ),
  _RegexRule(
    RegExp(r'(?<![\w.])bv\.(?!\w)', caseSensitive: false),
    'biovar',
  ),
  _RegexRule(
    RegExp(r'(?<![\w.])sv\.(?!\w)', caseSensitive: false),
    'serovar',
  ),
  _RegexRule(
    RegExp(r'(?<![\w.])cv\.(?!\w)', caseSensitive: false),
    'cultivar',
  ),
];

final List<_RegexRule> _leadingClusterRules = [
  _RegexRule(RegExp(r'^bd(?=[aeiouy])'), 'd'),
  _RegexRule(RegExp(r'^pt(?=[aeiouy])'), 't'),
  _RegexRule(RegExp(r'^ps(?=[aeiouy])'), 's'),
  _RegexRule(RegExp(r'^cn(?=[aeiouy])'), 'n'),
  _RegexRule(RegExp(r'^ct(?=[aeiouy])'), 't'),
  _RegexRule(RegExp(r'^mn(?=[aeiouy])'), 'n'),
  _RegexRule(RegExp(r'^pn(?=[aeiouy])'), 'n'),
  _RegexRule(RegExp(r'^gn(?=[aeiouy])'), 'n'),
  _RegexRule(RegExp(r'^rh(?=[aeiouy])'), 'r'),
  _RegexRule(RegExp(r'^wr(?=[aeiouy])'), 'r'),
  _RegexRule(RegExp(r'^pf(?=[aeiouy])'), 'f'),
  _RegexRule(RegExp(r'^kn(?=igh|ow)'), 'n'),
  _RegexRule(RegExp(r'^x(?=[aeiouy])'), 'z'),
];

/// Longest-first Greek and Latin combining prefixes frequently used in
/// biological compound names.
const List<_PrefixIpaRule> _combiningPrefixRules = [
  _PrefixIpaRule('staphylo', [
    _PhonemeToken.consonant('st'),
    _PhonemeToken.fixedVowel('æ', isHeavy: true),
    _PhonemeToken.consonant('f'),
    _PhonemeToken.fixedVowel('ɪ'),
    _PhonemeToken.consonant('l'),
    _PhonemeToken.linkingO(),
  ]),
  _PrefixIpaRule('saccharo', [
    _PhonemeToken.consonant('s'),
    _PhonemeToken.fixedVowel('æ', isHeavy: true),
    _PhonemeToken.consonant('k'),
    _PhonemeToken.fixedVowel('ə'),
    _PhonemeToken.consonant('ɹ'),
    _PhonemeToken.linkingO(),
  ]),
  _PrefixIpaRule('strepto', [
    _PhonemeToken.consonant('stɹ'),
    _PhonemeToken.fixedVowel('ɛ', isHeavy: true),
    _PhonemeToken.consonant('pt'),
    _PhonemeToken.linkingO(),
  ]),
  _PrefixIpaRule('psychro', [
    _PhonemeToken.consonant('s'),
    _PhonemeToken.fixedVowel('aɪ', isHeavy: true),
    _PhonemeToken.consonant('kɹ'),
    _PhonemeToken.linkingO(),
  ]),
  _PrefixIpaRule('methano', [
    _PhonemeToken.consonant('m'),
    _PhonemeToken.fixedVowel('ɛ'),
    _PhonemeToken.consonant('θ'),
    _PhonemeToken.fixedVowel('ə'),
    _PhonemeToken.consonant('n'),
    _PhonemeToken.linkingO(),
  ]),
  _PrefixIpaRule('erythro', [
    _PhonemeToken.fixedVowel('ɪ'),
    _PhonemeToken.consonant('ɹ'),
    _PhonemeToken.fixedVowel('ɪ', isHeavy: true),
    _PhonemeToken.consonant('θɹ'),
    _PhonemeToken.linkingO(),
  ]),
  _PrefixIpaRule('archaeo', [
    _PhonemeToken.fixedVowel('ɑː', isHeavy: true),
    _PhonemeToken.consonant('ɹk'),
    _PhonemeToken.fixedVowel('i'),
    _PhonemeToken.linkingO(),
  ]),
  _PrefixIpaRule('cephalo', [
    _PhonemeToken.consonant('s'),
    _PhonemeToken.fixedVowel('ɛ'),
    _PhonemeToken.consonant('f'),
    _PhonemeToken.fixedVowel('ə'),
    _PhonemeToken.consonant('l'),
    _PhonemeToken.linkingO(),
  ]),
  _PrefixIpaRule('cylindr', [
    _PhonemeToken.consonant('s'),
    _PhonemeToken.fixedVowel('ɪ'),
    _PhonemeToken.consonant('l'),
    _PhonemeToken.fixedVowel('ɪ', isHeavy: true),
    _PhonemeToken.consonant('ndɹ'),
  ]),
  _PrefixIpaRule('pseudo', [
    _PhonemeToken.consonant('s'),
    _PhonemeToken.fixedVowel('uː', isHeavy: true),
    _PhonemeToken.consonant('d'),
    _PhonemeToken.linkingO(),
  ]),
  _PrefixIpaRule('pneumo', [
    _PhonemeToken.consonant('n'),
    _PhonemeToken.fixedVowel('uː', isHeavy: true),
    _PhonemeToken.consonant('m'),
    _PhonemeToken.linkingO(),
  ]),
  _PrefixIpaRule('schizo', [
    _PhonemeToken.consonant('sk'),
    _PhonemeToken.fixedVowel('ɪ', isHeavy: true),
    _PhonemeToken.consonant('z'),
    _PhonemeToken.linkingO(),
  ]),
  _PrefixIpaRule('sclero', [
    _PhonemeToken.consonant('skl'),
    _PhonemeToken.fixedVowel('ɪ', isHeavy: true),
    _PhonemeToken.consonant('ɹ'),
    _PhonemeToken.linkingO(),
  ]),
  _PrefixIpaRule('entero', [
    _PhonemeToken.fixedVowel('ɛ', isHeavy: true),
    _PhonemeToken.consonant('nt'),
    _PhonemeToken.fixedVowel('ə'),
    _PhonemeToken.consonant('ɹ'),
    _PhonemeToken.linkingO(),
  ]),
  _PrefixIpaRule('echino', [
    _PhonemeToken.fixedVowel('ɪ'),
    _PhonemeToken.consonant('k'),
    _PhonemeToken.fixedVowel('aɪ', isHeavy: true),
    _PhonemeToken.consonant('n'),
    _PhonemeToken.linkingO(),
  ]),
  _PrefixIpaRule('hetero', [
    _PhonemeToken.consonant('h'),
    _PhonemeToken.fixedVowel('ɛ'),
    _PhonemeToken.consonant('t'),
    _PhonemeToken.fixedVowel('ə'),
    _PhonemeToken.consonant('ɹ'),
    _PhonemeToken.linkingO(),
  ]),
  _PrefixIpaRule('melano', [
    _PhonemeToken.consonant('m'),
    _PhonemeToken.fixedVowel('ɛ'),
    _PhonemeToken.consonant('l'),
    _PhonemeToken.fixedVowel('ə'),
    _PhonemeToken.consonant('n'),
    _PhonemeToken.linkingO(),
  ]),
  _PrefixIpaRule('chloro', [
    _PhonemeToken.consonant('kl'),
    _PhonemeToken.fixedVowel('ɔː', isHeavy: true),
    _PhonemeToken.consonant('ɹ'),
    _PhonemeToken.linkingO(),
  ]),
  _PrefixIpaRule('chromo', [
    _PhonemeToken.consonant('kɹ'),
    _PhonemeToken.fixedVowel('oʊ', isHeavy: true),
    _PhonemeToken.consonant('m'),
    _PhonemeToken.linkingO(),
  ]),
  _PrefixIpaRule('chryso', [
    _PhonemeToken.consonant('kɹ'),
    _PhonemeToken.fixedVowel('ɪ', isHeavy: true),
    _PhonemeToken.consonant('s'),
    _PhonemeToken.linkingO(),
  ]),
  _PrefixIpaRule('crypto', [
    _PhonemeToken.consonant('kɹ'),
    _PhonemeToken.fixedVowel('ɪ', isHeavy: true),
    _PhonemeToken.consonant('pt'),
    _PhonemeToken.linkingO(),
  ]),
  _PrefixIpaRule('thermo', [
    _PhonemeToken.consonant('θ'),
    _PhonemeToken.fixedVowel('ɜː', isHeavy: true),
    _PhonemeToken.consonant('ɹm'),
    _PhonemeToken.linkingO(),
  ]),
  _PrefixIpaRule('tricho', [
    _PhonemeToken.consonant('tɹ'),
    _PhonemeToken.fixedVowel('ɪ', isHeavy: true),
    _PhonemeToken.consonant('k'),
    _PhonemeToken.linkingO(),
  ]),
  _PrefixIpaRule('xantho', [
    _PhonemeToken.consonant('z'),
    _PhonemeToken.fixedVowel('æ', isHeavy: true),
    _PhonemeToken.consonant('nθ'),
    _PhonemeToken.linkingO(),
  ]),
  _PrefixIpaRule('palaeo', [
    _PhonemeToken.consonant('p'),
    _PhonemeToken.fixedVowel('eɪ', isHeavy: true),
    _PhonemeToken.consonant('l'),
    _PhonemeToken.fixedVowel('i'),
    _PhonemeToken.linkingO(),
  ]),
  _PrefixIpaRule('pleuro', [
    _PhonemeToken.consonant('pl'),
    _PhonemeToken.fixedVowel('uː', isHeavy: true),
    _PhonemeToken.consonant('ɹ'),
    _PhonemeToken.linkingO(),
  ]),
  _PrefixIpaRule('nephro', [
    _PhonemeToken.consonant('n'),
    _PhonemeToken.fixedVowel('ɛ', isHeavy: true),
    _PhonemeToken.consonant('fɹ'),
    _PhonemeToken.linkingO(),
  ]),
  _PrefixIpaRule('gnatho', [
    _PhonemeToken.consonant('n'),
    _PhonemeToken.fixedVowel('æ', isHeavy: true),
    _PhonemeToken.consonant('θ'),
    _PhonemeToken.linkingO(),
  ]),
  _PrefixIpaRule('arthro', [
    _PhonemeToken.fixedVowel('ɑː', isHeavy: true),
    _PhonemeToken.consonant('ɹθɹ'),
    _PhonemeToken.linkingO(),
  ]),
  _PrefixIpaRule('ginkgo', [
    _PhonemeToken.consonant('ɡ'),
    _PhonemeToken.fixedVowel('ɪ', isHeavy: true),
    _PhonemeToken.consonant('ŋk'),
    _PhonemeToken.linkingO(),
  ]),
  _PrefixIpaRule('syring', [
    _PhonemeToken.consonant('s'),
    _PhonemeToken.fixedVowel('ɪ'),
    _PhonemeToken.consonant('ɹ'),
    _PhonemeToken.fixedVowel('ɪ', isHeavy: true),
    _PhonemeToken.consonant('ŋɡ'),
  ]),
  _PrefixIpaRule('pyrami', [
    _PhonemeToken.consonant('p'),
    _PhonemeToken.fixedVowel('ɪ'),
    _PhonemeToken.consonant('ɹ'),
    _PhonemeToken.fixedVowel('æ', isHeavy: true),
    _PhonemeToken.consonant('m'),
    _PhonemeToken.fixedVowel('ɪ'),
  ]),
  _PrefixIpaRule('brachy', [
    _PhonemeToken.consonant('bɹ'),
    _PhonemeToken.fixedVowel('æ', isHeavy: true),
    _PhonemeToken.consonant('k'),
    _PhonemeToken.fixedVowel('i'),
  ]),
  _PrefixIpaRule('pachy', [
    _PhonemeToken.consonant('p'),
    _PhonemeToken.fixedVowel('æ', isHeavy: true),
    _PhonemeToken.consonant('k'),
    _PhonemeToken.fixedVowel('ɪ'),
  ]),
  _PrefixIpaRule('brady', [
    _PhonemeToken.consonant('bɹ'),
    _PhonemeToken.fixedVowel('æ', isHeavy: true),
    _PhonemeToken.consonant('d'),
    _PhonemeToken.fixedVowel('ɪ'),
  ]),
  _PrefixIpaRule('micro', [
    _PhonemeToken.consonant('m'),
    _PhonemeToken.fixedVowel('aɪ', isHeavy: true),
    _PhonemeToken.consonant('kɹ'),
    _PhonemeToken.linkingO(),
  ]),
  _PrefixIpaRule('macro', [
    _PhonemeToken.consonant('m'),
    _PhonemeToken.fixedVowel('æ', isHeavy: true),
    _PhonemeToken.consonant('kɹ'),
    _PhonemeToken.linkingO(),
  ]),
  _PrefixIpaRule('spiro', [
    _PhonemeToken.consonant('sp'),
    _PhonemeToken.fixedVowel('aɪ', isHeavy: true),
    _PhonemeToken.consonant('ɹ'),
    _PhonemeToken.linkingO(),
  ]),
  _PrefixIpaRule('rhizo', [
    _PhonemeToken.consonant('ɹ'),
    _PhonemeToken.fixedVowel('aɪ', isHeavy: true),
    _PhonemeToken.consonant('z'),
    _PhonemeToken.linkingO(),
  ]),
  _PrefixIpaRule('rhodo', [
    _PhonemeToken.consonant('ɹ'),
    _PhonemeToken.fixedVowel('oʊ', isHeavy: true),
    _PhonemeToken.consonant('d'),
    _PhonemeToken.linkingO(),
  ]),
  _PrefixIpaRule('cyano', [
    _PhonemeToken.consonant('s'),
    _PhonemeToken.fixedVowel('aɪ', isHeavy: true),
    _PhonemeToken.fixedVowel('ə'),
    _PhonemeToken.consonant('n'),
    _PhonemeToken.linkingO(),
  ]),
  _PrefixIpaRule('hydro', [
    _PhonemeToken.consonant('h'),
    _PhonemeToken.fixedVowel('aɪ', isHeavy: true),
    _PhonemeToken.consonant('dɹ'),
    _PhonemeToken.linkingO(),
  ]),
  _PrefixIpaRule('phyto', [
    _PhonemeToken.consonant('f'),
    _PhonemeToken.fixedVowel('aɪ', isHeavy: true),
    _PhonemeToken.consonant('t'),
    _PhonemeToken.linkingO(),
  ]),
  _PrefixIpaRule('phyco', [
    _PhonemeToken.consonant('f'),
    _PhonemeToken.fixedVowel('aɪ', isHeavy: true),
    _PhonemeToken.consonant('k'),
    _PhonemeToken.linkingO(),
  ]),
  _PrefixIpaRule('haemo', [
    _PhonemeToken.consonant('h'),
    _PhonemeToken.fixedVowel('iː', isHeavy: true),
    _PhonemeToken.consonant('m'),
    _PhonemeToken.linkingO(),
  ]),
  _PrefixIpaRule('ptero', [
    _PhonemeToken.consonant('t'),
    _PhonemeToken.fixedVowel('ɛ', isHeavy: true),
    _PhonemeToken.consonant('ɹ'),
    _PhonemeToken.linkingO(),
  ]),
  _PrefixIpaRule('cnido', [
    _PhonemeToken.consonant('n'),
    _PhonemeToken.fixedVowel('aɪ', isHeavy: true),
    _PhonemeToken.consonant('d'),
    _PhonemeToken.linkingO(),
  ]),
  _PrefixIpaRule('cteno', [
    _PhonemeToken.consonant('t'),
    _PhonemeToken.fixedVowel('iː', isHeavy: true),
    _PhonemeToken.consonant('n'),
    _PhonemeToken.linkingO(),
  ]),
  _PrefixIpaRule('cyclo', [
    _PhonemeToken.consonant('s'),
    _PhonemeToken.fixedVowel('aɪ', isHeavy: true),
    _PhonemeToken.consonant('kl'),
    _PhonemeToken.linkingO(),
  ]),
  _PrefixIpaRule('glyco', [
    _PhonemeToken.consonant('ɡl'),
    _PhonemeToken.fixedVowel('aɪ', isHeavy: true),
    _PhonemeToken.consonant('k'),
    _PhonemeToken.linkingO(),
  ]),
  _PrefixIpaRule('gymno', [
    _PhonemeToken.consonant('dʒ'),
    _PhonemeToken.fixedVowel('ɪ', isHeavy: true),
    _PhonemeToken.consonant('mn'),
    _PhonemeToken.linkingO(),
  ]),
  _PrefixIpaRule('diplo', [
    _PhonemeToken.consonant('d'),
    _PhonemeToken.fixedVowel('ɪ', isHeavy: true),
    _PhonemeToken.consonant('pl'),
    _PhonemeToken.linkingO(),
  ]),
  _PrefixIpaRule('haplo', [
    _PhonemeToken.consonant('h'),
    _PhonemeToken.fixedVowel('æ', isHeavy: true),
    _PhonemeToken.consonant('pl'),
    _PhonemeToken.linkingO(),
  ]),
  _PrefixIpaRule('flavo', [
    _PhonemeToken.consonant('fl'),
    _PhonemeToken.fixedVowel('eɪ', isHeavy: true),
    _PhonemeToken.consonant('v'),
    _PhonemeToken.linkingO(),
  ]),
  _PrefixIpaRule('nitro', [
    _PhonemeToken.consonant('n'),
    _PhonemeToken.fixedVowel('aɪ', isHeavy: true),
    _PhonemeToken.consonant('tɹ'),
    _PhonemeToken.linkingO(),
  ]),
  _PrefixIpaRule('neuro', [
    _PhonemeToken.consonant('n'),
    _PhonemeToken.fixedVowel('ʊ', isHeavy: true),
    _PhonemeToken.consonant('ɹ'),
    _PhonemeToken.linkingO(),
  ]),
  _PrefixIpaRule('leuco', [
    _PhonemeToken.consonant('l'),
    _PhonemeToken.fixedVowel('uː', isHeavy: true),
    _PhonemeToken.consonant('k'),
    _PhonemeToken.linkingO(),
  ]),
  _PrefixIpaRule('leuko', [
    _PhonemeToken.consonant('l'),
    _PhonemeToken.fixedVowel('uː', isHeavy: true),
    _PhonemeToken.consonant('k'),
    _PhonemeToken.linkingO(),
  ]),
  _PrefixIpaRule('lepto', [
    _PhonemeToken.consonant('l'),
    _PhonemeToken.fixedVowel('ɛ', isHeavy: true),
    _PhonemeToken.consonant('pt'),
    _PhonemeToken.linkingO(),
  ]),
  _PrefixIpaRule('litho', [
    _PhonemeToken.consonant('l'),
    _PhonemeToken.fixedVowel('ɪ', isHeavy: true),
    _PhonemeToken.consonant('θ'),
    _PhonemeToken.linkingO(),
  ]),
  _PrefixIpaRule('oligo', [
    _PhonemeToken.fixedVowel('ɑː', isHeavy: true),
    _PhonemeToken.consonant('l'),
    _PhonemeToken.fixedVowel('ɪ'),
    _PhonemeToken.consonant('ɡ'),
    _PhonemeToken.linkingO(),
  ]),
  _PrefixIpaRule('ortho', [
    _PhonemeToken.fixedVowel('ɔː', isHeavy: true),
    _PhonemeToken.consonant('ɹθ'),
    _PhonemeToken.linkingO(),
  ]),
  _PrefixIpaRule('osteo', [
    _PhonemeToken.fixedVowel('ɑː', isHeavy: true),
    _PhonemeToken.consonant('st'),
    _PhonemeToken.fixedVowel('i'),
    _PhonemeToken.linkingO(),
  ]),
  _PrefixIpaRule('paleo', [
    _PhonemeToken.consonant('p'),
    _PhonemeToken.fixedVowel('eɪ', isHeavy: true),
    _PhonemeToken.consonant('l'),
    _PhonemeToken.fixedVowel('i'),
    _PhonemeToken.linkingO(),
  ]),
  _PrefixIpaRule('photo', [
    _PhonemeToken.consonant('f'),
    _PhonemeToken.fixedVowel('oʊ', isHeavy: true),
    _PhonemeToken.consonant('t'),
    _PhonemeToken.linkingO(),
  ]),
  _PrefixIpaRule('platy', [
    _PhonemeToken.consonant('pl'),
    _PhonemeToken.fixedVowel('æ', isHeavy: true),
    _PhonemeToken.consonant('t'),
    _PhonemeToken.fixedVowel('i'),
  ]),
  _PrefixIpaRule('proto', [
    _PhonemeToken.consonant('pɹ'),
    _PhonemeToken.fixedVowel('oʊ', isHeavy: true),
    _PhonemeToken.consonant('t'),
    _PhonemeToken.linkingO(),
  ]),
  _PrefixIpaRule('sapro', [
    _PhonemeToken.consonant('s'),
    _PhonemeToken.fixedVowel('æ', isHeavy: true),
    _PhonemeToken.consonant('pɹ'),
    _PhonemeToken.linkingO(),
  ]),
  _PrefixIpaRule('sarco', [
    _PhonemeToken.consonant('s'),
    _PhonemeToken.fixedVowel('ɑː', isHeavy: true),
    _PhonemeToken.consonant('ɹk'),
    _PhonemeToken.linkingO(),
  ]),
  _PrefixIpaRule('sulfo', [
    _PhonemeToken.consonant('s'),
    _PhonemeToken.fixedVowel('ʌ', isHeavy: true),
    _PhonemeToken.consonant('lf'),
    _PhonemeToken.linkingO(),
  ]),
  _PrefixIpaRule('chemo', [
    _PhonemeToken.consonant('k'),
    _PhonemeToken.fixedVowel('iː', isHeavy: true),
    _PhonemeToken.consonant('m'),
    _PhonemeToken.linkingO(),
  ]),
  _PrefixIpaRule('coelo', [
    _PhonemeToken.consonant('s'),
    _PhonemeToken.fixedVowel('iː', isHeavy: true),
    _PhonemeToken.consonant('l'),
    _PhonemeToken.linkingO(),
  ]),
  _PrefixIpaRule('phaeo', [
    _PhonemeToken.consonant('f'),
    _PhonemeToken.fixedVowel('iː', isHeavy: true),
    _PhonemeToken.linkingO(),
  ]),
  _PrefixIpaRule('phago', [
    _PhonemeToken.consonant('f'),
    _PhonemeToken.fixedVowel('æ', isHeavy: true),
    _PhonemeToken.consonant('ɡ'),
    _PhonemeToken.linkingO(),
  ]),
  _PrefixIpaRule('gamma', [
    _PhonemeToken.consonant('ɡ'),
    _PhonemeToken.fixedVowel('æ', isHeavy: true),
    _PhonemeToken.consonant('m'),
    _PhonemeToken.fixedVowel('ə'),
  ]),
  _PrefixIpaRule('alpha', [
    _PhonemeToken.fixedVowel('æ', isHeavy: true),
    _PhonemeToken.consonant('lf'),
    _PhonemeToken.fixedVowel('ə'),
  ]),
  _PrefixIpaRule('delta', [
    _PhonemeToken.consonant('d'),
    _PhonemeToken.fixedVowel('ɛ', isHeavy: true),
    _PhonemeToken.consonant('lt'),
    _PhonemeToken.fixedVowel('ə'),
  ]),
  _PrefixIpaRule('aero', [
    _PhonemeToken.fixedVowel('ɛə', isHeavy: true),
    _PhonemeToken.consonant('ɹ'),
    _PhonemeToken.linkingO(),
  ]),
  _PrefixIpaRule('auto', [
    _PhonemeToken.fixedVowel('ɔː', isHeavy: true),
    _PhonemeToken.consonant('t'),
    _PhonemeToken.linkingO(),
  ]),
  _PrefixIpaRule('beta', [
    _PhonemeToken.consonant('b'),
    _PhonemeToken.fixedVowel('eɪ', isHeavy: true),
    _PhonemeToken.consonant('t'),
    _PhonemeToken.fixedVowel('ə'),
  ]),
  _PrefixIpaRule('cyto', [
    _PhonemeToken.consonant('s'),
    _PhonemeToken.fixedVowel('aɪ', isHeavy: true),
    _PhonemeToken.consonant('t'),
    _PhonemeToken.linkingO(),
  ]),
  _PrefixIpaRule('dino', [
    _PhonemeToken.consonant('d'),
    _PhonemeToken.fixedVowel('aɪ', isHeavy: true),
    _PhonemeToken.consonant('n'),
    _PhonemeToken.linkingO(),
  ]),
  _PrefixIpaRule('halo', [
    _PhonemeToken.consonant('h'),
    _PhonemeToken.fixedVowel('eɪ', isHeavy: true),
    _PhonemeToken.consonant('l'),
    _PhonemeToken.linkingO(),
  ]),
  _PrefixIpaRule('hemo', [
    _PhonemeToken.consonant('h'),
    _PhonemeToken.fixedVowel('iː', isHeavy: true),
    _PhonemeToken.consonant('m'),
    _PhonemeToken.linkingO(),
  ]),
  _PrefixIpaRule('lipo', [
    _PhonemeToken.consonant('l'),
    _PhonemeToken.fixedVowel('aɪ', isHeavy: true),
    _PhonemeToken.consonant('p'),
    _PhonemeToken.linkingO(),
  ]),
  _PrefixIpaRule('meso', [
    _PhonemeToken.consonant('m'),
    _PhonemeToken.fixedVowel('ɛ', isHeavy: true),
    _PhonemeToken.consonant('z'),
    _PhonemeToken.linkingO(),
  ]),
  _PrefixIpaRule('mono', [
    _PhonemeToken.consonant('m'),
    _PhonemeToken.fixedVowel('ɑː', isHeavy: true),
    _PhonemeToken.consonant('n'),
    _PhonemeToken.linkingO(),
  ]),
  _PrefixIpaRule('myco', [
    _PhonemeToken.consonant('m'),
    _PhonemeToken.fixedVowel('aɪ', isHeavy: true),
    _PhonemeToken.consonant('k'),
    _PhonemeToken.linkingO(),
  ]),
  _PrefixIpaRule('myxo', [
    _PhonemeToken.consonant('m'),
    _PhonemeToken.fixedVowel('ɪ', isHeavy: true),
    _PhonemeToken.consonant('ks'),
    _PhonemeToken.linkingO(),
  ]),
  _PrefixIpaRule('nano', [
    _PhonemeToken.consonant('n'),
    _PhonemeToken.fixedVowel('æ', isHeavy: true),
    _PhonemeToken.consonant('n'),
    _PhonemeToken.linkingO(),
  ]),
  _PrefixIpaRule('poly', [
    _PhonemeToken.consonant('p'),
    _PhonemeToken.fixedVowel('ɑː', isHeavy: true),
    _PhonemeToken.consonant('l'),
    _PhonemeToken.fixedVowel('i'),
  ]),
  _PrefixIpaRule('pyro', [
    _PhonemeToken.consonant('p'),
    _PhonemeToken.fixedVowel('aɪ', isHeavy: true),
    _PhonemeToken.consonant('ɹ'),
    _PhonemeToken.linkingO(),
  ]),
  _PrefixIpaRule('thio', [
    _PhonemeToken.consonant('θ'),
    _PhonemeToken.fixedVowel('aɪ', isHeavy: true),
    _PhonemeToken.linkingO(),
  ]),
  _PrefixIpaRule('xeno', [
    _PhonemeToken.consonant('z'),
    _PhonemeToken.fixedVowel('iː', isHeavy: true),
    _PhonemeToken.consonant('n'),
    _PhonemeToken.linkingO(),
  ]),
  _PrefixIpaRule('xero', [
    _PhonemeToken.consonant('z'),
    _PhonemeToken.fixedVowel('ɪ', isHeavy: true),
    _PhonemeToken.consonant('ɹ'),
    _PhonemeToken.linkingO(),
  ]),
  _PrefixIpaRule('zygo', [
    _PhonemeToken.consonant('z'),
    _PhonemeToken.fixedVowel('aɪ', isHeavy: true),
    _PhonemeToken.consonant('ɡ'),
    _PhonemeToken.linkingO(),
  ]),
  _PrefixIpaRule('neo', [
    _PhonemeToken.consonant('n'),
    _PhonemeToken.fixedVowel('i'),
    _PhonemeToken.linkingO(),
  ]),
  _PrefixIpaRule('geo', [
    _PhonemeToken.consonant('dʒ'),
    _PhonemeToken.fixedVowel('i'),
    _PhonemeToken.linkingO(),
  ]),
  _PrefixIpaRule('dys', [
    _PhonemeToken.consonant('d'),
    _PhonemeToken.fixedVowel('ɪ', isHeavy: true),
    _PhonemeToken.consonant('s'),
  ]),
  _PrefixIpaRule('syn', [
    _PhonemeToken.consonant('s'),
    _PhonemeToken.fixedVowel('ɪ', isHeavy: true),
    _PhonemeToken.consonant('n'),
  ]),
];

/// Longest-first Anglicized taxonomic and Latin adjectival suffix rules.
const List<_SuffixIpaRule> _taxonomicSuffixRules = [
  // Multi-syllable biological rank and compound endings
  _SuffixIpaRule(
    suffix: 'bacterium',
    minWordLength: 11,
    ipa: 'bæktˈɪɹiəm',
    syllableCount: 4,
    primarySyllableOffset: 1,
  ),
  _SuffixIpaRule(
    suffix: 'bacteria',
    minWordLength: 10,
    ipa: 'bæktˈɪɹiə',
    syllableCount: 4,
    primarySyllableOffset: 1,
  ),
  _SuffixIpaRule(
    suffix: 'bacillus',
    minWordLength: 10,
    ipa: 'bəsˈɪləs',
    syllableCount: 3,
    primarySyllableOffset: 1,
  ),
  _SuffixIpaRule(
    suffix: 'branchia',
    minWordLength: 10,
    ipa: 'bɹˈæŋkiə',
    syllableCount: 3,
  ),
  _SuffixIpaRule(
    suffix: 'cephalus',
    minWordLength: 10,
    ipa: 'sˈɛfələs',
    syllableCount: 3,
  ),
  _SuffixIpaRule(
    suffix: 'rhynchus',
    minWordLength: 10,
    ipa: 'ɹˈɪŋkəs',
    syllableCount: 2,
  ),
  _SuffixIpaRule(
    suffix: 'mycotina',
    minWordLength: 10,
    ipa: 'maɪkətˈaɪnə',
    syllableCount: 4,
    primarySyllableOffset: 2,
  ),
  _SuffixIpaRule(
    suffix: 'iformes',
    minWordLength: 9,
    ipa: 'ɪfˈɔːɹmiːz',
    syllableCount: 3,
    primarySyllableOffset: 1,
  ),
  _SuffixIpaRule(
    suffix: 'viridae',
    minWordLength: 9,
    ipa: 'vˈɪɹɪdiː',
    syllableCount: 3,
  ),
  _SuffixIpaRule(
    suffix: 'virinae',
    minWordLength: 9,
    ipa: 'vɪɹˈaɪniː',
    syllableCount: 3,
    primarySyllableOffset: 1,
  ),
  _SuffixIpaRule(
    suffix: 'virales',
    minWordLength: 9,
    ipa: 'vaɪɹˈeɪliːz',
    syllableCount: 3,
    primarySyllableOffset: 1,
  ),
  _SuffixIpaRule(
    suffix: 'phyceae',
    minWordLength: 9,
    ipa: 'fˈɪsiː',
    syllableCount: 2,
  ),
  _SuffixIpaRule(
    suffix: 'phytina',
    minWordLength: 9,
    ipa: 'fɪtˈaɪnə',
    syllableCount: 3,
    primarySyllableOffset: 1,
  ),
  _SuffixIpaRule(
    suffix: 'mycetes',
    minWordLength: 9,
    ipa: 'maɪsˈiːtiːz',
    syllableCount: 3,
    primarySyllableOffset: 1,
  ),
  _SuffixIpaRule(
    suffix: 'therium',
    minWordLength: 9,
    ipa: 'θˈɪɹiəm',
    syllableCount: 3,
  ),
  _SuffixIpaRule(
    suffix: 'ophilus',
    minWordLength: 9,
    ipa: 'ˈɑːfɪləs',
    syllableCount: 3,
  ),
  _SuffixIpaRule(
    suffix: 'ophilum',
    minWordLength: 9,
    ipa: 'ˈɑːfɪləm',
    syllableCount: 3,
  ),
  _SuffixIpaRule(
    suffix: 'stomata',
    minWordLength: 9,
    ipa: 'stˈɑːmətə',
    syllableCount: 3,
  ),
  _SuffixIpaRule(
    suffix: 'ophila',
    minWordLength: 8,
    ipa: 'ˈɑːfɪlə',
    syllableCount: 3,
  ),
  _SuffixIpaRule(
    suffix: 'optera',
    minWordLength: 8,
    ipa: 'ˈɑːptəɹə',
    syllableCount: 3,
  ),
  _SuffixIpaRule(
    suffix: 'ophora',
    minWordLength: 8,
    ipa: 'ˈɑːfəɹə',
    syllableCount: 3,
  ),
  _SuffixIpaRule(
    suffix: 'opsida',
    minWordLength: 8,
    ipa: 'ˈɑːpsɪdə',
    syllableCount: 3,
  ),
  _SuffixIpaRule(
    suffix: 'oideae',
    minWordLength: 8,
    ipa: 'ˈɔɪdiː',
    syllableCount: 2,
  ),
  _SuffixIpaRule(
    suffix: 'mycota',
    minWordLength: 8,
    ipa: 'maɪkˈoʊtə',
    syllableCount: 3,
    primarySyllableOffset: 1,
  ),
  _SuffixIpaRule(
    suffix: 'saurus',
    minWordLength: 8,
    ipa: 'sˈɔːɹəs',
    syllableCount: 2,
  ),
  _SuffixIpaRule(
    suffix: 'coccus',
    minWordLength: 8,
    ipa: 'kˈɑːkəs',
    syllableCount: 2,
  ),
  _SuffixIpaRule(
    suffix: 'bacter',
    minWordLength: 8,
    ipa: 'bˈæktɚ',
    syllableCount: 2,
  ),
  _SuffixIpaRule(
    suffix: 'morpha',
    minWordLength: 8,
    ipa: 'mˈɔːɹfə',
    syllableCount: 2,
  ),
  _SuffixIpaRule(
    suffix: 'gnatha',
    minWordLength: 8,
    ipa: 'ɡnəθə',
    syllableCount: 2,
    stressLastStemVowel: true,
  ),
  _SuffixIpaRule(
    suffix: 'rhoeae',
    minWordLength: 8,
    ipa: 'ɹˈiːi',
    syllableCount: 2,
  ),
  _SuffixIpaRule(
    suffix: 'gaster',
    minWordLength: 8,
    ipa: 'ɡˈæstɚ',
    syllableCount: 2,
  ),
  _SuffixIpaRule(
    suffix: 'carpus',
    minWordLength: 8,
    ipa: 'kˈɑːɹpəs',
    syllableCount: 2,
  ),
  _SuffixIpaRule(
    suffix: 'carpum',
    minWordLength: 8,
    ipa: 'kˈɑːɹpəm',
    syllableCount: 2,
  ),
  _SuffixIpaRule(
    suffix: 'florus',
    minWordLength: 8,
    ipa: 'flˈɔːɹəs',
    syllableCount: 2,
  ),
  _SuffixIpaRule(
    suffix: 'florum',
    minWordLength: 8,
    ipa: 'flˈɔːɹəm',
    syllableCount: 2,
  ),
  _SuffixIpaRule(
    suffix: 'sporus',
    minWordLength: 8,
    ipa: 'spˈɔːɹəs',
    syllableCount: 2,
  ),
  _SuffixIpaRule(
    suffix: 'sporum',
    minWordLength: 8,
    ipa: 'spˈɔːɹəm',
    syllableCount: 2,
  ),
  _SuffixIpaRule(
    suffix: 'phyllum',
    minWordLength: 9,
    ipa: 'fˈɪləm',
    syllableCount: 2,
  ),
  _SuffixIpaRule(
    suffix: 'phyllus',
    minWordLength: 9,
    ipa: 'fˈɪləs',
    syllableCount: 2,
  ),
  _SuffixIpaRule(
    suffix: 'phylla',
    minWordLength: 8,
    ipa: 'fˈɪlə',
    syllableCount: 2,
  ),
  _SuffixIpaRule(
    suffix: 'philus',
    minWordLength: 8,
    ipa: 'fˈɪləs',
    syllableCount: 2,
  ),
  _SuffixIpaRule(
    suffix: 'philum',
    minWordLength: 8,
    ipa: 'fˈɪləm',
    syllableCount: 2,
  ),
  _SuffixIpaRule(
    suffix: 'oides',
    minWordLength: 7,
    ipa: 'ˈɔɪdiːz',
    syllableCount: 2,
  ),
  _SuffixIpaRule(
    suffix: 'oidea',
    minWordLength: 7,
    ipa: 'ˈɔɪdiə',
    syllableCount: 3,
  ),
  _SuffixIpaRule(
    suffix: 'opoda',
    minWordLength: 7,
    ipa: 'ˈɑːpədə',
    syllableCount: 3,
  ),
  _SuffixIpaRule(
    suffix: 'apoda',
    minWordLength: 7,
    ipa: 'ˈæpədə',
    syllableCount: 3,
  ),
  _SuffixIpaRule(
    suffix: 'aceae',
    minWordLength: 7,
    ipa: 'ˈeɪsiː',
    syllableCount: 2,
  ),
  _SuffixIpaRule(
    suffix: 'virus',
    minWordLength: 7,
    ipa: 'vˈaɪɹəs',
    syllableCount: 2,
  ),
  _SuffixIpaRule(
    suffix: 'myces',
    minWordLength: 7,
    ipa: 'mˈaɪsiːz',
    syllableCount: 2,
  ),
  _SuffixIpaRule(
    suffix: 'monas',
    minWordLength: 7,
    ipa: 'mˈoʊnəs',
    syllableCount: 2,
  ),
  _SuffixIpaRule(
    suffix: 'opsis',
    minWordLength: 7,
    ipa: 'ˈɑːpsɪs',
    syllableCount: 2,
  ),
  _SuffixIpaRule(
    suffix: 'ensis',
    minWordLength: 7,
    ipa: 'ˈɛnsɪs',
    syllableCount: 2,
  ),
  _SuffixIpaRule(
    suffix: 'flora',
    minWordLength: 7,
    ipa: 'flˈɔːɹə',
    syllableCount: 2,
  ),
  _SuffixIpaRule(
    suffix: 'carpa',
    minWordLength: 7,
    ipa: 'kˈɑːɹpə',
    syllableCount: 2,
  ),
  _SuffixIpaRule(
    suffix: 'iacus',
    minWordLength: 7,
    ipa: 'ˈaɪəkəs',
    syllableCount: 3,
  ),
  _SuffixIpaRule(
    suffix: 'iacum',
    minWordLength: 7,
    ipa: 'ˈaɪəkəm',
    syllableCount: 3,
  ),
  _SuffixIpaRule(
    suffix: 'phyta',
    minWordLength: 7,
    ipa: 'fˈaɪtə',
    syllableCount: 2,
  ),
  _SuffixIpaRule(
    suffix: 'phila',
    minWordLength: 7,
    ipa: 'fˈɪlə',
    syllableCount: 2,
  ),
  _SuffixIpaRule(
    suffix: 'ptera',
    minWordLength: 7,
    ipa: 'ptəɹə',
    syllableCount: 2,
    stressLastStemVowel: true,
  ),
  _SuffixIpaRule(
    suffix: 'spora',
    minWordLength: 7,
    ipa: 'spˈɔːɹə',
    syllableCount: 2,
  ),
  _SuffixIpaRule(
    suffix: 'spira',
    minWordLength: 7,
    ipa: 'spˈaɪɹə',
    syllableCount: 2,
  ),
  _SuffixIpaRule(
    suffix: 'stoma',
    minWordLength: 7,
    ipa: 'stˈoʊmə',
    syllableCount: 2,
  ),
  _SuffixIpaRule(
    suffix: 'derma',
    minWordLength: 7,
    ipa: 'dˈɜːɹmə',
    syllableCount: 2,
  ),
  _SuffixIpaRule(
    suffix: 'rhiza',
    minWordLength: 7,
    ipa: 'ɹˈaɪzə',
    syllableCount: 2,
  ),
  _SuffixIpaRule(
    suffix: 'thrix',
    minWordLength: 7,
    ipa: 'θɹˈɪks',
    syllableCount: 1,
  ),
  _SuffixIpaRule(
    suffix: 'cetes',
    minWordLength: 7,
    ipa: 'sˈiːtiːz',
    syllableCount: 2,
  ),
  _SuffixIpaRule(
    suffix: 'soma',
    minWordLength: 6,
    ipa: 'sˈoʊmə',
    syllableCount: 2,
  ),
  _SuffixIpaRule(
    suffix: 'nema',
    minWordLength: 7,
    ipa: 'nˈiːmə',
    syllableCount: 2,
  ),
  _SuffixIpaRule(
    suffix: 'toda',
    minWordLength: 7,
    ipa: 'tˈoʊdə',
    syllableCount: 2,
  ),
  _SuffixIpaRule(
    suffix: 'itis',
    minWordLength: 8,
    ipa: 'ˈaɪtɪs',
    syllableCount: 2,
  ),
  _SuffixIpaRule(
    suffix: 'etum',
    minWordLength: 8,
    ipa: 'ˈiːtəm',
    syllableCount: 2,
  ),
  _SuffixIpaRule(
    suffix: 'ense',
    minWordLength: 7,
    ipa: 'ˈɛnsi',
    syllableCount: 2,
  ),
  _SuffixIpaRule(
    suffix: 'iaca',
    minWordLength: 7,
    ipa: 'ˈaɪəkə',
    syllableCount: 3,
  ),
  _SuffixIpaRule(
    suffix: 'idae',
    minWordLength: 6,
    ipa: 'ɪdiː',
    syllableCount: 2,
    stressLastStemVowel: true,
  ),
  _SuffixIpaRule(
    suffix: 'inae',
    minWordLength: 6,
    ipa: 'ˈaɪniː',
    syllableCount: 2,
  ),
  _SuffixIpaRule(
    suffix: 'ales',
    minWordLength: 6,
    ipa: 'ˈeɪliːz',
    syllableCount: 2,
  ),

  // Common Latin adjectival epithets
  _SuffixIpaRule(
    suffix: 'alis',
    minWordLength: 6,
    ipa: 'ˈeɪlɪs',
    syllableCount: 2,
  ),
  _SuffixIpaRule(
    suffix: 'aris',
    minWordLength: 6,
    ipa: 'ˈɛɹɪs',
    syllableCount: 2,
  ),
  _SuffixIpaRule(
    suffix: 'anus',
    minWordLength: 7,
    ipa: 'ˈeɪnəs',
    syllableCount: 2,
  ),
  _SuffixIpaRule(
    suffix: 'anum',
    minWordLength: 7,
    ipa: 'ˈeɪnəm',
    syllableCount: 2,
  ),
  _SuffixIpaRule(
    suffix: 'inus',
    minWordLength: 6,
    ipa: 'ˈaɪnəs',
    syllableCount: 2,
  ),
  _SuffixIpaRule(
    suffix: 'inum',
    minWordLength: 6,
    ipa: 'ˈaɪnəm',
    syllableCount: 2,
  ),
  _SuffixIpaRule(
    suffix: 'osus',
    minWordLength: 6,
    ipa: 'ˈoʊsəs',
    syllableCount: 2,
  ),
  _SuffixIpaRule(
    suffix: 'osum',
    minWordLength: 6,
    ipa: 'ˈoʊsəm',
    syllableCount: 2,
  ),
  _SuffixIpaRule(
    suffix: 'atus',
    minWordLength: 6,
    ipa: 'ˈeɪtəs',
    syllableCount: 2,
  ),
  _SuffixIpaRule(
    suffix: 'atum',
    minWordLength: 6,
    ipa: 'ˈeɪtəm',
    syllableCount: 2,
  ),
  _SuffixIpaRule(
    suffix: 'ale',
    minWordLength: 6,
    ipa: 'ˈeɪli',
    syllableCount: 2,
  ),
  _SuffixIpaRule(
    suffix: 'are',
    minWordLength: 6,
    ipa: 'ˈɛɹi',
    syllableCount: 2,
  ),
  _SuffixIpaRule(
    suffix: 'ana',
    minWordLength: 6,
    ipa: 'ˈeɪnə',
    syllableCount: 2,
  ),
  _SuffixIpaRule(
    suffix: 'ina',
    minWordLength: 6,
    ipa: 'ˈaɪnə',
    syllableCount: 2,
  ),
  _SuffixIpaRule(
    suffix: 'osa',
    minWordLength: 6,
    ipa: 'ˈoʊsə',
    syllableCount: 2,
  ),
  _SuffixIpaRule(
    suffix: 'ata',
    minWordLength: 6,
    ipa: 'ˈeɪtə',
    syllableCount: 2,
  ),

  // Modern prokaryotic phylum suffix (-ota) and short taxonomic suffixes
  _SuffixIpaRule(
    suffix: 'ota',
    minWordLength: 6,
    ipa: 'ˈoʊtə',
    syllableCount: 2,
  ),
  _SuffixIpaRule(
    suffix: 'oma',
    minWordLength: 7,
    ipa: 'ˈoʊmə',
    syllableCount: 2,
  ),
  _SuffixIpaRule(
    suffix: 'ago',
    minWordLength: 6,
    ipa: 'ˈeɪɡoʊ',
    syllableCount: 2,
  ),
  _SuffixIpaRule(
    suffix: 'igo',
    minWordLength: 6,
    ipa: 'ˈaɪɡoʊ',
    syllableCount: 2,
  ),
  _SuffixIpaRule(
    suffix: 'ugo',
    minWordLength: 6,
    ipa: 'ˈuːɡoʊ',
    syllableCount: 2,
  ),
  _SuffixIpaRule(
    suffix: 'zoa',
    minWordLength: 5,
    ipa: 'zˈoʊə',
    syllableCount: 2,
  ),
  _SuffixIpaRule(
    suffix: 'ii',
    minWordLength: 4,
    ipa: 'iːaɪ',
    syllableCount: 2,
    stressLastStemVowel: true,
  ),
];

/// Anglicized Latin final-syllable endings when no taxonomic suffix matched.
const List<_EndingIpaRule> _finalEndingRules = [
  _EndingIpaRule(
    ending: 'us',
    minWordLength: 4,
    tokens: [
      _PhonemeToken.fixedVowel('ə'),
      _PhonemeToken.consonant('s'),
    ],
  ),
  _EndingIpaRule(
    ending: 'um',
    minWordLength: 4,
    tokens: [
      _PhonemeToken.fixedVowel('ə'),
      _PhonemeToken.consonant('m'),
    ],
  ),
  _EndingIpaRule(
    ending: 'is',
    minWordLength: 4,
    tokens: [
      _PhonemeToken.fixedVowel('ɪ'),
      _PhonemeToken.consonant('s'),
    ],
  ),
  _EndingIpaRule(
    ending: 'es',
    minWordLength: 4,
    tokens: [
      _PhonemeToken.fixedVowel('iː', isHeavy: true),
      _PhonemeToken.consonant('z'),
    ],
  ),
  _EndingIpaRule(
    ending: 'er',
    minWordLength: 4,
    tokens: [_PhonemeToken.fixedVowel('ɚ')],
  ),
  _EndingIpaRule(
    ending: 'or',
    minWordLength: 4,
    tokens: [_PhonemeToken.fixedVowel('ɚ')],
  ),
  _EndingIpaRule(
    ending: 'ar',
    minWordLength: 4,
    tokens: [_PhonemeToken.fixedVowel('ɚ')],
  ),
  _EndingIpaRule(
    ending: 'ae',
    minWordLength: 4,
    tokens: [_PhonemeToken.fixedVowel('iː', isHeavy: true)],
  ),
  _EndingIpaRule(
    ending: 'a',
    minWordLength: 3,
    tokens: [_PhonemeToken.fixedVowel('ə')],
  ),
  _EndingIpaRule(
    ending: 'e',
    minWordLength: 3,
    tokens: [_PhonemeToken.fixedVowel('i')],
  ),
  _EndingIpaRule(
    ending: 'i',
    minWordLength: 3,
    tokens: [_PhonemeToken.fixedVowel('aɪ', isHeavy: true)],
  ),
];

const Map<String, String> _digitIpa = {
  '0': 'zˈiːɹoʊ',
  '1': 'wˈʌn',
  '2': 'tˈuː',
  '3': 'θɹˈiː',
  '4': 'fˈɔːɹ',
  '5': 'fˈaɪv',
  '6': 'sˈɪks',
  '7': 'sˈɛvən',
  '8': 'ˈeɪt',
  '9': 'nˈaɪn',
};

const Map<String, String> _letterNameIpa = {
  'a': 'ˈeɪ',
  'b': 'bˈiː',
  'c': 'sˈiː',
  'd': 'dˈiː',
  'e': 'ˈiː',
  'f': 'ˈɛf',
  'g': 'dʒˈiː',
  'h': 'ˈeɪtʃ',
  'i': 'ˈaɪ',
  'j': 'dʒˈeɪ',
  'k': 'kˈeɪ',
  'l': 'ˈɛl',
  'm': 'ˈɛm',
  'n': 'ˈɛn',
  'o': 'ˈoʊ',
  'p': 'pˈiː',
  'q': 'kjˈuː',
  'r': 'ˈɑːɹ',
  's': 'ˈɛs',
  't': 'tˈiː',
  'u': 'jˈuː',
  'v': 'vˈiː',
  'w': 'dˈʌbəljˌuː',
  'x': 'ˈɛks',
  'y': 'wˈaɪ',
  'z': 'zˈiː',
};

const Map<int, String> _diacriticFoldMap = {
  // Latin-1 Supplement (U+00C0..U+00FF, preserving U+00D7 '×' and U+00F7 '÷')
  0x00C0: 'A', 0x00C1: 'A', 0x00C2: 'A', 0x00C3: 'A', 0x00C4: 'A', 0x00C5: 'A',
  0x00C6: 'Ae',
  0x00C7: 'C',
  0x00C8: 'E', 0x00C9: 'E', 0x00CA: 'E', 0x00CB: 'E',
  0x00CC: 'I', 0x00CD: 'I', 0x00CE: 'I', 0x00CF: 'I',
  0x00D0: 'D',
  0x00D1: 'N',
  0x00D2: 'O', 0x00D3: 'O', 0x00D4: 'O', 0x00D5: 'O', 0x00D6: 'O', 0x00D8: 'O',
  0x00D9: 'U', 0x00DA: 'U', 0x00DB: 'U', 0x00DC: 'U',
  0x00DD: 'Y',
  0x00DE: 'Th',
  0x00DF: 'ss',
  0x00E0: 'a', 0x00E1: 'a', 0x00E2: 'a', 0x00E3: 'a', 0x00E4: 'a', 0x00E5: 'a',
  0x00E6: 'ae',
  0x00E7: 'c',
  0x00E8: 'e', 0x00E9: 'e', 0x00EA: 'e', 0x00EB: 'e',
  0x00EC: 'i', 0x00ED: 'i', 0x00EE: 'i', 0x00EF: 'i',
  0x00F0: 'd',
  0x00F1: 'n',
  0x00F2: 'o', 0x00F3: 'o', 0x00F4: 'o', 0x00F5: 'o', 0x00F6: 'o', 0x00F8: 'o',
  0x00F9: 'u', 0x00FA: 'u', 0x00FB: 'u', 0x00FC: 'u',
  0x00FD: 'y',
  0x00FE: 'th',
  0x00FF: 'y',

  // Latin Extended-A (U+0100..U+017F)
  0x0100: 'A', 0x0101: 'a', 0x0102: 'A', 0x0103: 'a', 0x0104: 'A', 0x0105: 'a',
  0x0106: 'C', 0x0107: 'c', 0x0108: 'C', 0x0109: 'c', 0x010A: 'C', 0x010B: 'c',
  0x010C: 'C', 0x010D: 'c',
  0x010E: 'D', 0x010F: 'd', 0x0110: 'D', 0x0111: 'd',
  0x0112: 'E', 0x0113: 'e', 0x0114: 'E', 0x0115: 'e', 0x0116: 'E', 0x0117: 'e',
  0x0118: 'E', 0x0119: 'e', 0x011A: 'E', 0x011B: 'e',
  0x011C: 'G', 0x011D: 'g', 0x011E: 'G', 0x011F: 'g', 0x0120: 'G', 0x0121: 'g',
  0x0122: 'G', 0x0123: 'g',
  0x0124: 'H', 0x0125: 'h', 0x0126: 'H', 0x0127: 'h',
  0x0128: 'I', 0x0129: 'i', 0x012A: 'I', 0x012B: 'i', 0x012C: 'I', 0x012D: 'i',
  0x012E: 'I', 0x012F: 'i', 0x0130: 'I', 0x0131: 'i',
  0x0132: 'Ij', 0x0133: 'ij',
  0x0134: 'J', 0x0135: 'j',
  0x0136: 'K', 0x0137: 'k', 0x0138: 'k',
  0x0139: 'L', 0x013A: 'l', 0x013B: 'L', 0x013C: 'l', 0x013D: 'L', 0x013E: 'l',
  0x013F: 'L', 0x0140: 'l', 0x0141: 'L', 0x0142: 'l',
  0x0143: 'N', 0x0144: 'n', 0x0145: 'N', 0x0146: 'n', 0x0147: 'N', 0x0148: 'n',
  0x0149: 'n', 0x014A: 'Ng', 0x014B: 'ng',
  0x014C: 'O', 0x014D: 'o', 0x014E: 'O', 0x014F: 'o', 0x0150: 'O', 0x0151: 'o',
  0x0152: 'Oe', 0x0153: 'oe',
  0x0154: 'R', 0x0155: 'r', 0x0156: 'R', 0x0157: 'r', 0x0158: 'R', 0x0159: 'r',
  0x015A: 'S', 0x015B: 's', 0x015C: 'S', 0x015D: 's', 0x015E: 'S', 0x015F: 's',
  0x0160: 'S', 0x0161: 's',
  0x0162: 'T', 0x0163: 't', 0x0164: 'T', 0x0165: 't', 0x0166: 'T', 0x0167: 't',
  0x0168: 'U', 0x0169: 'u', 0x016A: 'U', 0x016B: 'u', 0x016C: 'U', 0x016D: 'u',
  0x016E: 'U', 0x016F: 'u', 0x0170: 'U', 0x0171: 'u', 0x0172: 'U', 0x0173: 'u',
  0x0174: 'W', 0x0175: 'w',
  0x0176: 'Y', 0x0177: 'y', 0x0178: 'Y',
  0x0179: 'Z', 0x017A: 'z', 0x017B: 'Z', 0x017C: 'z', 0x017D: 'Z', 0x017E: 'z',
  0x017F: 's',

  // Romanian comma-below S/T and capital sharp S
  0x0218: 'S', 0x0219: 's', 0x021A: 'T', 0x021B: 't',
  0x1E9E: 'SS',
};

/// Curated Anglicized KittenTTS IPA dictionary for common NCBI taxonomy
/// descriptors and iconic or irregular biological taxa.
const Map<String, String> _knownWordIpa = {
  // Common NCBI and English taxonomy descriptors
  'root': 'ɹˈuːt',
  'cellular': 'sˈɛljʊlɚ',
  'organism': 'ˈɔːɹɡənˌɪzəm',
  'organisms': 'ˈɔːɹɡənˌɪzəmz',
  'species': 'spˈiːʃiːz',
  'subspecies': 'sˈʌbspiːʃiːz',
  'variety': 'vəɹˈaɪəti',
  'forma': 'fˈɔːɹmə',
  'specialis': 'spˌɛʃiˈeɪlɪs',
  'strain': 'stɹˈeɪn',
  'series': 'sˈɪɹiːz',
  'affinis': 'əfˈaɪnɪs',
  'confer': 'kənfˈɜːɹ',
  'virus': 'vˈaɪɹəs',
  'viruses': 'vˈaɪɹəsɪz',
  'bacteria': 'bæktˈɪɹiə',
  'bacterium': 'bæktˈɪɹiəm',
  'archaea': 'ɑːɹkˈiːə',
  'eukaryota': 'jˌuːkæɹiˈoʊtə',
  'eukaryotes': 'jˌuːkˈæɹiˌoʊts',
  'unclassified': 'ʌnklˈæsɪfˌaɪd',
  'uncultured': 'ʌnkˈʌltʃɚd',
  'unidentified': 'ˌʌnaɪdˈɛntɪfˌaɪd',
  'environmental': 'ɛnvˌaɪɹənmˈɛntəl',
  'sample': 'sˈæmpəl',
  'samples': 'sˈæmpəlz',
  'other': 'ˈʌðɚ',
  'sequence': 'sˈiːkwəns',
  'sequences': 'sˈiːkwənsɪz',
  'metagenome': 'mˈɛtədʒˌiːnoʊm',
  'group': 'ɡɹˈuːp',
  'complex': 'kˈɑːmplɛks',
  'clade': 'klˈeɪd',
  'hybrid': 'hˈaɪbɹɪd',
  'candidatus': 'kˌændɪdˈeɪtəs',
  'incertae': 'ɪnsˈɜːɹtiː',
  'sedis': 'sˈiːdɪs',
  'synthetic': 'sɪnθˈɛtɪk',
  'construct': 'kˈɑːnstɹʌkt',
  'vector': 'vˈɛktɚ',
  'isolate': 'ˈaɪsəleɪt',
  'serovar': 'sˈɪɹoʊvˌɑːɹ',
  'biovar': 'bˈaɪoʊvˌɑːɹ',
  'pathovar': 'pˈæθoʊvˌɑːɹ',
  'cultivar': 'kˈʌltɪvˌɑːɹ',
  'nothosubspecies': 'nˌoʊθoʊsˈʌbspiːʃiːz',
  'nothovariety': 'nˌoʊθoʊvəɹˈaɪəti',
  'subgenus': 'sˈʌbdʒiːnəs',
  'subfamily': 'sˈʌbfæmɪli',
  'genus': 'dʒˈiːnəs',
  'family': 'fˈæmɪli',
  'order': 'ˈɔːɹdɚ',
  'class': 'klˈæs',
  'phylum': 'fˈaɪləm',
  'kingdom': 'kˈɪŋdəm',
  'domain': 'doʊmˈeɪn',
  'tribe': 'tɹˈaɪb',
  'nova': 'nˈoʊvə',
  'novum': 'nˈoʊvəm',
  'sensu': 'sˈɛnsuː',
  'lato': 'lˈɑːtoʊ',
  'stricto': 'stɹˈɪktoʊ',
  'severe': 'sɪvˈɪɹ',
  'acute': 'əkjˈuːt',
  'respiratory': 'ɹˈɛspɪɹətˌɔːɹi',
  'syndrome': 'sˈɪndɹoʊm',
  'human': 'hjˈuːmən',
  'immunodeficiency': 'ɪmjˌuːnoʊdɪfˈɪʃənsi',
  'mosaic': 'moʊzˈeɪɪk',
  'rabies': 'ɹˈeɪbiːz',
  'ebola': 'ɪbˈoʊlə',
  'ebolavirus': 'ɪbˈoʊləvˌaɪɹəs',
  'influenza': 'ˌɪnfluːˈɛnzə',
  'herpes': 'hˈɜːɹpiːz',
  'herpesvirus': 'hˈɜːɹpiːzvˌaɪɹəs',
  'alphaherpesvirus': 'ˌælfəhˈɜːɹpiːzvˌaɪɹəs',
  'betaherpesvirus': 'bˌeɪtəhˈɜːɹpiːzvˌaɪɹəs',
  'gammaherpesvirus': 'ɡˌæməhˈɜːɹpiːzvˌaɪɹəs',
  'coronavirus': 'kəɹˈoʊnəvˌaɪɹəs',
  'bacteriophage': 'bæktˈɪɹioʊfˌeɪdʒ',
  'phage': 'fˈeɪdʒ',
  'zaire': 'zɑːˈɪɹ',
  'dengue': 'dˈɛŋɡi',
  'zika': 'zˈiːkə',
  'measles': 'mˈiːzəlz',
  'mumps': 'mˈʌmps',
  'rubella': 'ɹuːbˈɛlə',
  'yellow': 'jˈɛloʊ',
  'fever': 'fˈiːvɚ',
  'bovine': 'bˈoʊvaɪn',
  'porcine': 'pˈɔːɹsaɪn',
  'avian': 'ˈeɪviən',
  'murine': 'mjˈʊɹaɪn',
  'feline': 'fˈiːlaɪn',
  'canine': 'kˈeɪnaɪn',
  'equine': 'ˈiːkwaɪn',
  'simian': 'sˈɪmiən',
  'swine': 'swˈaɪn',
  'mouse': 'mˈaʊs',
  'monkey': 'mˈʌŋki',
  'leaf': 'lˈiːf',
  'curl': 'kˈɜːɹl',
  'wilt': 'wˈɪlt',
  'stripe': 'stɹˈaɪp',
  'streak': 'stɹˈiːk',
  'mottle': 'mˈɑːtəl',
  'spotted': 'spˈɑːtɪd',
  'dwarf': 'dwˈɔːɹf',
  'necrosis': 'nɛkɹˈoʊsɪs',
  'blight': 'blˈaɪt',
  'vein': 'vˈeɪn',
  'type': 'tˈaɪp',
  'subtype': 'sˈʌbtaɪp',
  'genotype': 'dʒˈiːnoʊtˌaɪp',
  'lineage': 'lˈɪniɪdʒ',
  'variant': 'vˈɛɹiənt',
  'associated': 'əsˈoʊsieɪtɪd',
  'like': 'lˈaɪk',
  'related': 'ɹɪlˈeɪtɪd',
  'endogenous': 'ɛndˈɑːdʒɪnəs',
  'filamentous': 'fˌɪləmˈɛntəs',
  'marine': 'məɹˈiːn',
  'soil': 'sˈɔɪl',
  'clone': 'klˈoʊn',
  'mutant': 'mjˈuːtənt',
  'lambda': 'lˈæmdə',
  'alpha': 'ˈælfə',
  'gamma': 'ɡˈæmə',
  'delta': 'dˈɛltə',
  'epsilon': 'ˈɛpsɪlɑːn',
  'omega': 'oʊmˈeɪɡə',
  'in': 'ˈɪn',
  'of': 'ˈʌv',
  'and': 'ˈænd',
  'the': 'ðə',

  // Iconic and irregular biological taxa
  'homo': 'hˈoʊmoʊ',
  'sapiens': 'sˈeɪpiɛnz',
  'escherichia': 'ˌɛʃɚˈɪkiə',
  'coli': 'kˈoʊlaɪ',
  'shigella': 'ʃɪɡˈɛlə',
  'shigae': 'ʃˈɪɡiː',
  'citrus': 'sˈɪtɹəs',
  'citri': 'sˈɪtɹaɪ',
  'iguana': 'ɪɡwˈɑːnə',
  'primates': 'pɹaɪmˈeɪtiːz',
  'pylori': 'paɪlˈɔːɹaɪ',
  'jejuni': 'dʒɪdʒˈuːnaɪ',
  'anthracis': 'ænθɹˈeɪsɪs',
  'jirovecii': 'jˌɪɹoʊvˈɛtsiːaɪ',
  'reuteri': 'ɹˈɔɪtɪɹaɪ',
  'roqueforti': 'ɹˌoʊkfˈɔːɹtaɪ',
  'boletus': 'boʊlˈiːtəs',
  'euglena': 'juːɡlˈiːnə',
  'psilocybe': 'sˌaɪloʊsˈaɪbi',
  'acacia': 'əkˈeɪʃə',
  'hydrangea': 'haɪdɹˈeɪndʒə',
  'bougainvillea': 'bˌuːɡənvˈɪliə',
  'thuja': 'θˈuːjə',
  'buddleja': 'bˈʌdliə',
  'quinoa': 'kˈiːnwɑː',
  'cacao': 'kəkˈaʊ',
  'cinchona': 'sɪŋkˈoʊnə',
  'dahlia': 'dˈɑːliə',
  'ascaris': 'ˈæskəɹɪs',
  'macaca': 'məkˈɑːkə',
  'commune': 'kəmjˈuːni',
  'casei': 'kˈeɪsiaɪ',
  'danaus': 'dənˈeɪəs',
  'periplaneta': 'pˌɛɹɪplənˈiːtə',
  'osteichthyes': 'ˌɑːstiˈɪkθiiːz',
  'papaya': 'pəpˈaɪə',
  'walkeri': 'wˈɔːkɪɹaɪ',
  'youngii': 'jˈʌŋiːaɪ',
  'beijerinckii': 'bˌaɪjɪɹˈɪŋkiːaɪ',
  'panthera': 'pænθˈɪɹə',
  'leo': 'lˈiːoʊ',
  'tigris': 'tˈaɪɡɹɪs',
  'tyrannosaurus': 'tɪɹˌænəsˈɔːɹəs',
  'rex': 'ɹˈɛks',
  'staphylococcus': 'stˌæfɪloʊkˈɑːkəs',
  'aureus': 'ˈɔːɹiəs',
  'arabidopsis': 'əɹˌæbɪdˈɑːpsɪs',
  'thaliana': 'θˌæliˈɑːnə',
  'drosophila': 'dɹəsˈɑːfɪlə',
  'melanogaster': 'mˌɛlənoʊɡˈæstɚ',
  'caenorhabditis': 'sˌiːnoʊɹæbdˈaɪtɪs',
  'elegans': 'ˈɛlɪɡænz',
  'saccharomyces': 'sˌækəɹoʊmˈaɪsiːz',
  'cerevisiae': 'sˌɛɹɪvˈɪsiiː',
  'mus': 'mˈʌs',
  'musculus': 'mˈʌskjʊləs',
  'danio': 'dˈɑːnioʊ',
  'rerio': 'ɹˈɪɹioʊ',
  'felis': 'fˈiːlɪs',
  'catus': 'kˈætəs',
  'canis': 'kˈeɪnɪs',
  'lupus': 'lˈuːpəs',
  'rattus': 'ɹˈætəs',
  'norvegicus': 'nɔːɹvˈiːdʒɪkəs',
  'bos': 'bˈɑːs',
  'taurus': 'tˈɔːɹəs',
  'gallus': 'ɡˈæləs',
  'zea': 'zˈiːə',
  'mays': 'mˈeɪz',
  'oryza': 'əɹˈaɪzə',
  'sativa': 'sətˈiːvə',
  'mycobacterium': 'mˌaɪkoʊbæktˈɪɹiəm',
  'tuberculosis': 'tjuːbˌɜːɹkjʊlˈoʊsɪs',
  'pseudomonas': 'sˌuːdəmˈoʊnəs',
  'aeruginosa': 'ɛəɹˌuːdʒɪnˈoʊsə',
  'bacillus': 'bəsˈɪləs',
  'subtilis': 'sˈʌbtɪlɪs',
  'clostridium': 'klɑːstɹˈɪdiəm',
  'difficile': 'dˌɪfɪsˈiːl',
  'plasmodium': 'plæzmˈoʊdiəm',
  'falciparum': 'fælsˈɪpəɹəm',
  'aedes': 'iːˈiːdiːz',
  'aegypti': 'ɪdʒˈɪptaɪ',
  'anopheles': 'ənˈɑːfəliːz',
  'gambiae': 'ɡˈæmbiiː',
  'xenopus': 'zˈɛnəpəs',
  'laevis': 'lˈiːvɪs',
  'cnidaria': 'naɪdˈɛɹiə',
  'ctenophora': 'tɪnˈɑːfəɹə',
  'chordata': 'kɔːɹdˈɑːtə',
  'echinodermata': 'ɪkˌaɪnoʊdˈɜːɹmətə',
  'arthropoda': 'ɑːɹθɹˈɑːpədə',
  'mollusca': 'məlˈʌskə',
  'mammalia': 'məmˈeɪliə',
  'aves': 'ˈeɪviːz',
  'reptilia': 'ɹɛptˈɪliə',
  'amphibia': 'æmfˈɪbiə',
  'insecta': 'ɪnsˈɛktə',
  'arachnida': 'əɹˈæknɪdə',
  'plantae': 'plˈæntiː',
  'fungi': 'fˈʌndʒaɪ',
  'animalia': 'ˌænɪmˈeɪliə',
  'aloe': 'ˈæloʊ',
  'vera': 'vˈɪɹə',
  'ginkgo': 'ɡˈɪŋkoʊ',
  'biloba': 'baɪlˈoʊbə',
  'fuchsia': 'fjˈuːʃə',
  'sequoia': 'sɪkwˈɔɪə',
  'eucalyptus': 'jˌuːkəlˈɪptəs',
  'chrysanthemum': 'kɹɪsˈænθəməm',
  'pterodactylus': 'tˌɛɹədˈæktɪləs',
  'archaeopteryx': 'ˌɑːɹkiˈɑːptəɹɪks',
  'coelacanth': 'sˈiːləkænθ',
  'amoeba': 'əmˈiːbə',
  'platanus': 'plˈætənəs',
};
