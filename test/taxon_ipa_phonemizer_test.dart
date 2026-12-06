import 'package:flutter_test/flutter_test.dart';
import 'package:ncbi_taxonomy_explorer/utils/taxon_ipa_phonemizer.dart';

void _expectValidKittenIpa(String ipa) {
  expect(ipa.runes.length, lessThanOrEqualTo(380));
  expect(
    ipa,
    isNot(contains('ʧ')),
    reason: 'Untrained ligature ʧ (U+02A7) must be normalized to tʃ in "$ipa"',
  );
  expect(
    ipa,
    isNot(contains('ʤ')),
    reason: 'Untrained ligature ʤ (U+02A4) must be normalized to dʒ in "$ipa"',
  );
  for (final rune in ipa.runes) {
    expect(
      kKittenValidTokenCodepoints.contains(rune),
      isTrue,
      reason:
          'Unexpected rune U+${rune.toRadixString(16).toUpperCase()} '
          '("${String.fromCharCode(rune)}") in "$ipa"',
    );
  }
}

void main() {
  group('phonemizeScientificNameToKittenIpa', () {
    test('returns empty string and empty codepoints for blank or '
        'unpronounceable inputs', () {
      const blankInputs = [
        '',
        '   \t\n  ',
        '[ ]',
        "''",
        '""',
        '‘’“”',
        '... --- !?',
        '()',
        '🧬🦠',
      ];

      for (final input in blankInputs) {
        expect(phonemizeScientificNameToKittenIpa(input), '');
        expect(phonemizeScientificNameToKittenCodepoints(input), isEmpty);
      }
    });

    test('produces curated KittenTTS IPA for iconic species and NCBI '
        'descriptors', () {
      final cases = <String, String>{
        'Homo sapiens': 'hˈoʊmoʊ sˈeɪpiɛnz',
        'Escherichia coli': 'ˌɛʃɚˈɪkiə kˈoʊlaɪ',
        'root': 'ɹˈuːt',
        'cellular organisms': 'sˈɛljʊlɚ ˈɔːɹɡənˌɪzəmz',
        'Archaea': 'ɑːɹkˈiːə',
        'Eukaryota': 'jˌuːkæɹiˈoʊtə',
        'Panthera leo': 'pænθˈɪɹə lˈiːoʊ',
        'Tyrannosaurus rex': 'tɪɹˌænəsˈɔːɹəs ɹˈɛks',
        'Staphylococcus aureus': 'stˌæfɪloʊkˈɑːkəs ˈɔːɹiəs',
        'Caenorhabditis elegans': 'sˌiːnoʊɹæbdˈaɪtɪs ˈɛlɪɡænz',
        'Saccharomyces cerevisiae': 'sˌækəɹoʊmˈaɪsiːz sˌɛɹɪvˈɪsiiː',
        'unclassified Bacteria': 'ʌnklˈæsɪfˌaɪd bæktˈɪɹiə',
        'unidentified Bacteria': 'ˌʌnaɪdˈɛntɪfˌaɪd bæktˈɪɹiə',
        'incertae sedis': 'ɪnsˈɜːɹtiː sˈiːdɪs',
        'Aloe vera': 'ˈæloʊ vˈɪɹə',
        'Ginkgo biloba': 'ɡˈɪŋkoʊ baɪlˈoʊbə',
        'Cnidaria': 'naɪdˈɛɹiə',
        'Ctenophora': 'tɪnˈɑːfəɹə',
      };

      for (final entry in cases.entries) {
        final ipa = phonemizeScientificNameToKittenIpa(entry.key);
        expect(ipa, entry.value, reason: 'Input: ${entry.key}');
        _expectValidKittenIpa(ipa);
        expect(
          phonemizeScientificNameToKittenCodepoints(entry.key),
          ipa.runes.toList(),
        );
      }
    });

    test('handles brackets, quotes, and rank/nomenclature abbreviations', () {
      expect(
        phonemizeScientificNameToKittenIpa('[Clostridium] difficile'),
        'klɑːstɹˈɪdiəm dˌɪfɪsˈiːl',
      );
      expect(
        phonemizeScientificNameToKittenIpa(
          'Mycobacterium tuberculosis subsp. tuberculosis',
        ),
        'mˌaɪkoʊbæktˈɪɹiəm tjuːbˌɜːɹkjʊlˈoʊsɪs sˈʌbspiːʃiːz tjuːbˌɜːɹkjʊlˈoʊsɪs',
      );
      expect(
        phonemizeScientificNameToKittenIpa('Canis lupus ssp. familiaris'),
        startsWith('kˈeɪnɪs lˈuːpəs sˈʌbspiːʃiːz '),
      );
      expect(
        phonemizeScientificNameToKittenIpa('Puccinia graminis f. sp. tritici'),
        contains('fˈɔːɹmə spˌɛʃiˈeɪlɪs'),
      );
      expect(
        phonemizeScientificNameToKittenIpa('Brassica oleracea var. italica'),
        contains('vəɹˈaɪəti'),
      );
      expect(
        phonemizeScientificNameToKittenIpa('Homo aff. sapiens'),
        'hˈoʊmoʊ əfˈaɪnɪs sˈeɪpiɛnz',
      );
      expect(
        phonemizeScientificNameToKittenIpa('Homo cf. sapiens'),
        'hˈoʊmoʊ kənfˈɜːɹ sˈeɪpiɛnz',
      );
      expect(
        phonemizeScientificNameToKittenIpa('Solanum ser. Tuberosa'),
        contains('sˈɪɹiːz'),
      );
      expect(
        phonemizeScientificNameToKittenIpa('Escherichia coli str. K-12'),
        'ˌɛʃɚˈɪkiə kˈoʊlaɪ stɹˈeɪn kˈeɪ wˈʌn tˈuː',
      );
    });

    test('pronounces alphanumeric strain and code tokens via letter names '
        'and digits', () {
      expect(
        phonemizeScientificNameToKittenIpa('Escherichia coli K-12'),
        'ˌɛʃɚˈɪkiə kˈoʊlaɪ kˈeɪ wˈʌn tˈuː',
      );
      expect(
        phonemizeScientificNameToKittenIpa('Bacillus sp. 123'),
        'bəsˈɪləs spˈiːʃiːz wˈʌn tˈuː θɹˈiː',
      );
      expect(
        phonemizeScientificNameToKittenIpa('H1N1'),
        'ˈeɪtʃ wˈʌn ˈɛn wˈʌn',
      );
      expect(
        phonemizeScientificNameToKittenIpa('O157:H7'),
        'ˈoʊ wˈʌn fˈaɪv sˈɛvən ˈeɪtʃ sˈɛvən',
      );
      expect(
        phonemizeScientificNameToKittenIpa('0123456789'),
        'zˈiːɹoʊ wˈʌn tˈuː θɹˈiː fˈɔːɹ fˈaɪv sˈɪks sˈɛvən ˈeɪt nˈaɪn',
      );
    });

    test('phonemizes unknown and synthetic Latinate and Greek taxa with '
        'Anglicized rules and stress', () {
      final rosaceae = phonemizeScientificNameToKittenIpa('Rosaceae');
      expect(rosaceae, endsWith('ˈeɪsiː'));
      expect(rosaceae, startsWith('ɹ'));
      _expectValidKittenIpa(rosaceae);

      final hominidae = phonemizeScientificNameToKittenIpa('Hominidae');
      expect(hominidae, endsWith('ɪdiː'));
      expect(hominidae, contains('ˈ'));
      _expectValidKittenIpa(hominidae);

      final homininae = phonemizeScientificNameToKittenIpa('Homininae');
      expect(homininae, endsWith('ˈaɪniː'));
      _expectValidKittenIpa(homininae);

      final bacillales = phonemizeScientificNameToKittenIpa('Bacillales');
      expect(bacillales, endsWith('ˈeɪliːz'));
      expect(bacillales, contains('s'));
      _expectValidKittenIpa(bacillales);

      final pteridium = phonemizeScientificNameToKittenIpa(
        'Pteridium aquilinum',
      );
      expect(pteridium, startsWith('t'));
      expect(pteridium, contains('kw'));
      expect(pteridium, endsWith('əm'));
      _expectValidKittenIpa(pteridium);

      final cnidoblastus = phonemizeScientificNameToKittenIpa('Cnidoblastus');
      expect(cnidoblastus, startsWith('n'));
      expect(cnidoblastus, endsWith('əs'));
      expect(cnidoblastus, contains('ˈ'));
      _expectValidKittenIpa(cnidoblastus);

      final ctenomyidae = phonemizeScientificNameToKittenIpa('Ctenomyidae');
      expect(ctenomyidae, startsWith('t'));
      expect(ctenomyidae, endsWith('ɪdiː'));
      expect(ctenomyidae, contains('ˈ'));
      _expectValidKittenIpa(ctenomyidae);

      final rhodophyta = phonemizeScientificNameToKittenIpa('Rhodophyta');
      expect(rhodophyta, startsWith('ɹ'));
      expect(rhodophyta, endsWith('fˈaɪtə'));
      _expectValidKittenIpa(rhodophyta);

      final staphylococcaceae = phonemizeScientificNameToKittenIpa(
        'Staphylococcaceae',
      );
      expect(staphylococcaceae, contains('f'));
      expect(staphylococcaceae, endsWith('kˈeɪsiː'));
      _expectValidKittenIpa(staphylococcaceae);

      final aeromonas = phonemizeScientificNameToKittenIpa(
        'Aeromonas hydrophila',
      );
      expect(aeromonas, startsWith('ɛəɹ'));
      expect(aeromonas, contains('mˈoʊnəs'));
      expect(aeromonas, endsWith('ə'));
      _expectValidKittenIpa(aeromonas);
    });

    test('applies 2-pass stress-aware vowel quality, schwa reduction, '
        'hiatus lengthening, and secondary stress', () {
      // Stressed open penultimate vowels take Anglicized long values.
      expect(phonemizeScientificNameToKittenIpa('Pinus'), 'pˈaɪnəs');
      expect(phonemizeScientificNameToKittenIpa('Ficus'), 'fˈaɪkəs');
      expect(phonemizeScientificNameToKittenIpa('Beta'), 'bˈiːtə');
      expect(phonemizeScientificNameToKittenIpa('Solanum'), 'soʊlˈeɪnəm');

      // Word-final -er / -or / -ar reduce cleanly to /ɚ/.
      expect(phonemizeScientificNameToKittenIpa('Acer'), 'ˈeɪsɚ');
      expect(phonemizeScientificNameToKittenIpa('Piper'), 'pˈaɪpɚ');
      expect(phonemizeScientificNameToKittenIpa('Minor'), 'mˈaɪnɚ');
      expect(phonemizeScientificNameToKittenIpa('Major'), 'mˈeɪdʒɚ');
      expect(phonemizeScientificNameToKittenIpa('Cancer'), 'kˈænsɚ');

      // Unstressed open `a` reduces to schwa, and long words get secondary stress.
      final salamandra = phonemizeScientificNameToKittenIpa('Salamandra');
      expect(salamandra, 'sˌæləmˈændɹə');
      _expectValidKittenIpa(salamandra);

      final enterobacteriaceae = phonemizeScientificNameToKittenIpa(
        'Enterobacteriaceae',
      );
      expect(enterobacteriaceae, 'ˌɛntəɹoʊbæktɪɹiˈeɪsiː');
      expect(enterobacteriaceae, isNot(contains('iːiː')));
      _expectValidKittenIpa(enterobacteriaceae);

      // -oideae and -phyceae also avoid doubled long iːiː.
      expect(phonemizeScientificNameToKittenIpa('Rosoideae'), endsWith('ˈɔɪdiː'));
      expect(
        phonemizeScientificNameToKittenIpa('Phaeophyceae'),
        endsWith('fˈɪsiː'),
      );

      // withKittenTerminalPunctuation appends '.' once and respects 380-rune cap.
      final homoCodepoints = phonemizeScientificNameToKittenCodepoints(
        'Homo sapiens',
      );
      final withDot = withKittenTerminalPunctuation(homoCodepoints);
      expect(withDot.last, 0x002E);
      expect(withKittenTerminalPunctuation(withDot), withDot);
      expect(withKittenTerminalPunctuation(const <int>[]), isEmpty);

      // Antepenult before consonant + hiatus (-ia/-ium): o/a lengthen, i stays short.
      expect(phonemizeScientificNameToKittenIpa('Magnolia'), 'mæɡnˈoʊliə');
      expect(phonemizeScientificNameToKittenIpa('Geranium'), 'dʒɪɹˈeɪniəm');
      expect(phonemizeScientificNameToKittenIpa('Delphinium'), 'dɛlfˈɪniəm');

      // Stressed e before single r + i -> /ɪɹi/.
      expect(phonemizeScientificNameToKittenIpa('Listeria'), 'lɪstˈɪɹiə');
    });

    test('handles expanded taxonomic suffixes, adjectival epithets, '
        'combining prefixes, and final -e', () {
      // Modern prokaryotic phyla (-ota), viruses, orders, and compound roots.
      final bacillota = phonemizeScientificNameToKittenIpa('Bacillota');
      expect(bacillota, endsWith('ˈoʊtə'));
      expect(bacillota, contains('ˌ'));
      _expectValidKittenIpa(bacillota);

      final pseudomonadota = phonemizeScientificNameToKittenIpa(
        'Pseudomonadota',
      );
      expect(pseudomonadota, startsWith('sˌuːdoʊ'));
      expect(pseudomonadota, endsWith('ˈoʊtə'));
      _expectValidKittenIpa(pseudomonadota);

      expect(
        phonemizeScientificNameToKittenIpa('Lentivirus'),
        endsWith('vˈaɪɹəs'),
      );
      expect(
        phonemizeScientificNameToKittenIpa('Coronaviridae'),
        endsWith('vˈɪɹɪdiː'),
      );
      expect(
        phonemizeScientificNameToKittenIpa('Passeriformes'),
        endsWith('ɪfˈɔːɹmiːz'),
      );
      expect(
        phonemizeScientificNameToKittenIpa('Lepidoptera'),
        endsWith('ˈɑːptəɹə'),
      );
      expect(phonemizeScientificNameToKittenIpa('Diptera'), 'dˈɪptəɹə');
      expect(
        phonemizeScientificNameToKittenIpa('Streptomyces'),
        'stɹˌɛptoʊmˈaɪsiːz',
      );
      expect(
        phonemizeScientificNameToKittenIpa('Thermophilus'),
        'θɜːɹmˈɑːfɪləs',
      );
      expect(
        phonemizeScientificNameToKittenIpa('Haemophilus'),
        'hiːmˈɑːfɪləs',
      );
      expect(
        phonemizeScientificNameToKittenIpa('Microbacterium'),
        'mˌaɪkɹoʊbæktˈɪɹiəm',
      );
      expect(
        phonemizeScientificNameToKittenIpa('Cyanobacteria'),
        'sˌaɪənoʊbæktˈɪɹiə',
      );
      expect(
        phonemizeScientificNameToKittenIpa('Spirochaetota'),
        startsWith('spˌaɪɹoʊ'),
      );
      expect(
        phonemizeScientificNameToKittenIpa('Rhizobium'),
        startsWith('ɹaɪz'),
      );

      // Common Latin adjectival epithets and non-silent final -e.
      expect(
        phonemizeScientificNameToKittenIpa('africanus'),
        endsWith('ˈeɪnəs'),
      );
      expect(phonemizeScientificNameToKittenIpa('marinus'), endsWith('ˈaɪnəs'));
      expect(
        phonemizeScientificNameToKittenIpa('spinosus'),
        endsWith('ˈoʊsəs'),
      );
      expect(
        phonemizeScientificNameToKittenIpa('maculata'),
        endsWith('ˈeɪtə'),
      );
      expect(
        phonemizeScientificNameToKittenIpa('officinalis'),
        endsWith('ˈeɪlɪs'),
      );
      expect(
        phonemizeScientificNameToKittenIpa('officinale'),
        endsWith('ˈeɪli'),
      );
      expect(
        phonemizeScientificNameToKittenIpa('vulgaris'),
        endsWith('ˈɛɹɪs'),
      );
      expect(phonemizeScientificNameToKittenIpa('vulgare'), endsWith('ˈɛɹi'));
      expect(phonemizeScientificNameToKittenIpa('commune'), endsWith('i'));
      expect(
        phonemizeScientificNameToKittenIpa('coralloides'),
        endsWith('ˈɔɪdiːz'),
      );
    });

    test('fixes initial y, gu/ngu labiovelars, Greek sch, and 3-char '
        'digraph+liquid onset clusters', () {
      // Initial y + vowel -> consonant /j/ (not /aɪ/).
      final yersinia = phonemizeScientificNameToKittenIpa('Yersinia');
      expect(yersinia, startsWith('j'));
      expect(yersinia, 'jɜːɹsˈɪniə');
      expect(phonemizeScientificNameToKittenIpa('Yucca'), 'jˈʌkə');

      // gu / ngu + a/e/i/o -> /ɡw/ / /ŋɡw/.
      expect(phonemizeScientificNameToKittenIpa('Anguilla'), 'æŋɡwˈɪlə');
      expect(
        phonemizeScientificNameToKittenIpa('Sanguinaria'),
        contains('ŋɡw'),
      );
      expect(phonemizeScientificNameToKittenIpa('Iguana'), contains('ɡw'));

      // Greek sch -> /sk/ while German Escherichia stays /ʃ/.
      final schistosoma = phonemizeScientificNameToKittenIpa('Schistosoma');
      expect(schistosoma, startsWith('sk'));
      expect(schistosoma, endsWith('sˈoʊmə'));
      expect(
        phonemizeScientificNameToKittenIpa('Schizophyllum'),
        'skˌɪzoʊfˈɪləm',
      );
      expect(phonemizeScientificNameToKittenIpa('Escherichia'), 'ˌɛʃɚˈɪkiə');

      // 3-char Greek onset clusters (chr, phr, thr, chl, phl) keep prior vowel open.
      final achromobacter = phonemizeScientificNameToKittenIpa('Achromobacter');
      expect(achromobacter, startsWith('əkɹ'));
      expect(achromobacter, endsWith('bˈæktɚ'));
      _expectValidKittenIpa(achromobacter);
    });

    test(
      'uses /tʃ/ for English and geographic ch eponyms/toponyms while keeping '
      'Classical Greek ch as /k/',
      () {
        // Pachycladon (Greek pachy- -> /k/) + cheesemanii / cheesemania (Thomas Cheeseman -> /tʃ/).
        expect(
          phonemizeScientificNameToKittenIpa('Pachycladon cheesemanii'),
          'pækˈɪklədɑːn tʃiːzmˈæniːaɪ',
        );
        expect(
          phonemizeScientificNameToKittenIpa('Pachycladon cheesemania'),
          'pækˈɪklədɑːn tʃiːzmˈeɪniə',
        );
        expect(
          phonemizeScientificNameToKittenIpa('cheesmanii'),
          'tʃiːzmˈæniːaɪ',
        );
        expect(
          normalizeKittenIpaAffricates('ʧiːz ʤʌmp'),
          'tʃiːz dʒʌmp',
        );

        // English & modern eponyms -> /tʃ/.
        for (final eponym in const [
          'chapmanii',
          'churchillii',
          'chamberlainii',
          'charlesii',
          'richardsii',
          'blanchardii',
          'chenii',
          'changii',
          'fletcheri',
        ]) {
          final ipa = phonemizeScientificNameToKittenIpa(eponym);
          expect(ipa, contains('tʃ'), reason: 'Expected /tʃ/ in "$eponym": $ipa');
          _expectValidKittenIpa(ipa);
        }
        // churchillii has two /tʃ/ sounds (`ch` + `ch`).
        expect(
          'tʃ'.allMatches(phonemizeScientificNameToKittenIpa('churchillii')),
          hasLength(2),
        );

        // Geographic epithets -> /tʃ/.
        for (final toponym in const [
          'chinensis',
          'chilensis',
          'chihuahuensis',
          'chathamensis',
          'manchurica',
          'sichuanensis',
        ]) {
          final ipa = phonemizeScientificNameToKittenIpa(toponym);
          expect(
            ipa,
            contains('tʃ'),
            reason: 'Expected /tʃ/ in "$toponym": $ipa',
          );
          _expectValidKittenIpa(ipa);
        }

        // Classical Greek and German ch roots must remain /k/ (no /tʃ/).
        for (final hardChWord in const [
          'Pachycladon',
          'Chilopoda',
          'Characeae',
          'Chenopodium',
          'Monachus',
          'Echinococcus',
          'Trichoderma',
          'Chlamydomonas',
          'kochii',
          'bachii',
        ]) {
          final ipa = phonemizeScientificNameToKittenIpa(hardChWord);
          expect(
            ipa,
            contains('k'),
            reason: 'Expected /k/ in "$hardChWord": $ipa',
          );
          expect(
            ipa,
            isNot(contains('tʃ')),
            reason: 'Unexpected /tʃ/ in "$hardChWord": $ipa',
          );
          _expectValidKittenIpa(ipa);
        }
      },
    );

    test(
      'handles Greek linking-o, intervocalic rr/rh, German sch/umlauts, '
      'eponym ng/g, missing suffixes, abbreviations, and virus descriptors',
      () {
        final expectedCases = <String, String>{
          // Greek linking-o shortens to /ɑː/ under antepenult stress, while
          // keeping /oʊ/ before consonant+hiatus (-iae/-ium).
          'Diplodocus carnegii': 'dɪplˈɑːdoʊkəs kɑːɹnˈɛɡiːaɪ',
          'Trichophyton rubrum': 'tɹɪkˈɑːfɪtɑːn ɹˈuːbɹəm',
          'Phytophthora infestans': 'faɪtˈɑːfθoʊɹə ɪnfˈɛstæns',
          'Palaeognathae': 'pˌeɪliˈɑːɡnəθiː',
          'Streptococcus pneumoniae': 'stɹˌɛptoʊkˈɑːkəs nuːmˈoʊniiː',
          'Rhizobium leguminosarum': 'ɹaɪzˈoʊbiəm lˌɛɡʊmɪnˈɑːsəɹəm',
          'Rhizopus stolonifer': 'ɹˈaɪzoʊpəs stoʊlˈɑːnɪfɚ',

          // Medial unstressed linking-o before st/sp, intervocalic rr/rh.
          'Deuterostomia': 'dˌjuːtɪɹoʊstˈoʊmiə',
          'Branchiostoma': 'bɹˌænkioʊstˈoʊmə',
          'Peronospora': 'pˌɛɹoʊnoʊspˈɔːɹə',
          'Lumbricus terrestris': 'lˈʌmbɹɪkəs tɛɹˈɛstɹɪs',
          'Antirrhinum majus': 'æntɪɹˈaɪnəm mˈeɪdʒəs',
          'Euphorbia pulcherrima': 'juːfˈɔːɹbiə pʌlkˈɛɹɪmə',
          'Oncorhynchus mykiss': 'ɑːnkoʊɹˈɪŋkəs mˈaɪkɪs',
          'Bradyrhizobium': 'bɹˌædɪɹɪzˈoʊbiəm',

          // Word-initial oo-, hard/soft g, medial -gnatha, initial bd-, syn/dys/cylindr.
          'Oomycota': 'ˌoʊoʊmaɪkˈoʊtə',
          'Oomycetes': 'ˌoʊoʊmaɪsˈiːtiːz',
          'Algae': 'ˈældʒiː',
          'Ginkgoaceae': 'ɡˌɪŋkoʊˈeɪsiː',
          'Eggerthella': 'ɛɡɜːɹθˈɛlə',
          'Entognatha': 'ɛntˈɑːɡnəθə',
          'Chaetognatha': 'kiːtˈɑːɡnəθə',
          'Bdellovibrio': 'dˌɛloʊvˈɪbɹioʊ',
          'Anabaena cylindrica': 'ənəbˈiːnə sɪlˈɪndɹɪkə',
          'Synechococcus': 'sˌɪnɪkoʊkˈɑːkəs',
          'Synapsida': 'sɪnˈæpsɪdə',
          'Shigella dysenteriae': 'ʃɪɡˈɛlə dˌɪsɛntˈɪɹiiː',

          // Expanded taxonomic suffixes and vowel hiatus rules.
          'Magnolia grandiflora': 'mæɡnˈoʊliə ɡɹˌændɪflˈɔːɹə',
          'Agaricus bisporus': 'əɡˈæɹɪkəs bɪspˈɔːɹəs',
          'Treponema pallidum': 'tɹˌɛpoʊnˈiːmə pˈælɪdəm',
          'Nematoda': 'nˌɛmətˈoʊdə',
          'Plantago': 'plæntˈeɪɡoʊ',
          'Ustilago maydis': 'ʌstɪlˈeɪɡoʊ mˈeɪdɪs',
          'Tricholoma': 'tɹˌɪkoʊlˈoʊmə',
          'Leptospira': 'lˌɛptoʊspˈaɪɹə',
          'Hepatitis B virus': 'hˌɛpətˈaɪtɪs bˈiː vˈaɪɹəs',
          'Equisetum arvense': 'ɪkwɪsˈiːtəm ɑːɹvˈɛnsi',
          'Neisseria gonorrhoeae': 'naɪsˈɪɹiə ɡˌɑːnɑːɹˈiːi',
          'Osteichthyes': 'ˌɑːstiˈɪkθiiːz',
          'Narcissus poeticus': 'nɑːɹsˈɪsəs poʊˈɛtɪkəs',
          'Cryptococcus neoformans': 'kɹˌɪptoʊkˈɑːkəs nˌioʊfˈɔːɹmæns',
          'Takifugu rubripes': 'təkˈɪfʊɡuː ɹˈuːbɹɪpiːz',
          'Komagataella phaffii': 'kˌɑːməɡətəˈɛlə fˈæfiːaɪ',
          'aegyptiaca': 'iːdʒɪptˈaɪəkə',
          'pyrenaica': 'pˌaɪɹɪnˈeɪɪkə',

          // Eponyms, toponyms, German sch/tsch/umlauts, and Greek controls.
          'Welwitschia mirabilis': 'wɛlwˈɪtʃiə mɪɹˈæbɪlɪs',
          'Chinchilla lanigera': 'tʃɪntʃˈɪlə lənˈɪdʒɪɹə',
          'Moschus': 'mˈɑːskəs',
          'Actinopterygii': 'ˌæktɪnɑːptɪɹˈɪdʒiːaɪ',
          'Sarcopterygii': 'sˌɑːɹkoʊptɪɹˈɪdʒiːaɪ',
          'fischeri': 'fˈɪʃɪɹaɪ',
          'schmidtii': 'ʃmˈɪtiːaɪ',
          'schneideri': 'ʃnˈaɪdɪɹaɪ',
          'schulzii': 'ʃˈʌlziːaɪ',
          'buschii': 'bˈʌʃiːaɪ',
          'flemingii': 'flɪmˈɪŋiːaɪ',
          'wyomingensis': 'wˌaɪoʊmɪŋˈɛnsɪs',
          'heidelbergensis': 'hˌaɪdɛlbɜːɹɡˈɛnsɪs',
          'thunbergii': 'θʌnbˈɜːɹɡiːaɪ',
          'galapagensis': 'ɡˌæləpəɡˈɛnsɪs',
          'Elaeis guineensis': 'ɪlˈiːɪs ɡˌɪniˈɛnsɪs',
          'guentheri': 'ɡˈuːnθɪɹaɪ',
          'muelleri': 'mˈuːlɪɹaɪ',
          'kruegeri': 'kɹˈuːɡɪɹaɪ',
          'wrightii': 'ɹˈaɪtiːaɪ',
          'cartwrightii': 'kɑːɹtɹˈaɪtiːaɪ',
          'knightii': 'nˈaɪtiːaɪ',
          'Naegleria fowleri': 'niːɡlˈɪɹiə fˈaʊlɪɹaɪ',
          'taylori': 'tˈeɪloʊɹaɪ',
          'harveyi': 'hˈɑːɹviaɪ',
          'shawii': 'ʃˈɔːiːaɪ',
          'okinawensis': 'oʊkˌɪnəwˈɛnsɪs',
          'Ehrlichia': 'ɛɹlˈɪkiə',
          'johnsonii': 'dʒɑːnsˈɑːniːaɪ',
          'Faecalibacterium prausnitzii': 'fˌiːkəlɪbæktˈɪɹiəm pɹɔːsnˈɪtsiːaɪ',
          'Gaeumannomyces graminis': 'ɡˌɔɪmænoʊmˈaɪsiːz ɡɹˈæmɪnɪs',
          'kobayashii': 'kˌɑːbəjˈæʃiːaɪ',
          'taiwanensis': 'tˌaɪwənˈɛnsɪs',
          'thailandensis': 'tˌaɪlændˈɛnsɪs',
          'shigae': 'ʃˈɪɡiː',

          // Abbreviations, hybrids, viruses, and iconic irregulars.
          'Xanthomonas oryzae pv. oryzae':
              'zˌænθoʊmˈoʊnəs ˈɑːɹɪziː pˈæθoʊvˌɑːɹ ˈɑːɹɪziː',
          'Brucella melitensis bv. 1':
              'bɹʊsˈɛlə mˌɛlɪtˈɛnsɪs bˈaɪoʊvˌɑːɹ wˈʌn',
          'Brassica oleracea cv. Capitata':
              'bɹˈæsɪkə oʊlɪɹˈeɪsiə kˈʌltɪvˌɑːɹ kˌæpɪtˈeɪtə',
          'Bacillus sp. nov.': 'bəsˈɪləs spˈiːʃiːz nˈoʊvə',
          'Citrus × sinensis': 'sˈɪtɹəs ˈɛks sɪnˈɛnsɪs',
          'Severe acute respiratory syndrome coronavirus 2':
              'sɪvˈɪɹ əkjˈuːt ɹˈɛspɪɹətˌɔːɹi sˈɪndɹoʊm kəɹˈoʊnəvˌaɪɹəs tˈuː',
          'Tobacco mosaic virus': 'toʊbˈækoʊ moʊzˈeɪɪk vˈaɪɹəs',
          'Human immunodeficiency virus 1':
              'hjˈuːmən ɪmjˌuːnoʊdɪfˈɪʃənsi vˈaɪɹəs wˈʌn',
          'Zaire ebolavirus': 'zɑːˈɪɹ ɪbˈoʊləvˌaɪɹəs',
          'Iguana iguana': 'ɪɡwˈɑːnə ɪɡwˈɑːnə',
          'Primates': 'pɹaɪmˈeɪtiːz',
          'Helicobacter pylori': 'hˌɛlɪkoʊbˈæktɚ paɪlˈɔːɹaɪ',
          'Campylobacter jejuni': 'kˌæmpɪloʊbˈæktɚ dʒɪdʒˈuːnaɪ',
          'Bacillus anthracis': 'bəsˈɪləs ænθɹˈeɪsɪs',
          'Pneumocystis jirovecii': 'nˌuːmoʊsˈɪstɪs jˌɪɹoʊvˈɛtsiːaɪ',
          'Limosilactobacillus reuteri': 'lˌɪmoʊsɪlæktoʊbəsˈɪləs ɹˈɔɪtɪɹaɪ',
          'Penicillium roqueforti': 'pˌɛnɪsˈɪliəm ɹˌoʊkfˈɔːɹtaɪ',
          'Boletus edulis': 'boʊlˈiːtəs ˈɛdʊlɪs',
          'Euglena gracilis': 'juːɡlˈiːnə ɡɹˈæsɪlɪs',
        };

        for (final entry in expectedCases.entries) {
          final ipa = phonemizeScientificNameToKittenIpa(entry.key);
          expect(ipa, entry.value, reason: 'Input: ${entry.key}');
          _expectValidKittenIpa(ipa);
        }
      },
    );

    test('validates all outputs across diverse scientific names and enforces '
        '380-rune cap', () {
      const diverseNames = [
        'Rosaceae',
        'Rosoideae',
        'Hominidae',
        'Homininae',
        'Bacillales',
        'Ascomycetes',
        'Basidiomycota',
        'Pteridium aquilinum',
        'Cnidoblastus',
        'Ctenomyidae',
        'Rhodophyta',
        'Staphylococcaceae',
        'Aeromonas hydrophila',
        'Mycobacterium tuberculosis subsp. tuberculosis',
        '[Clostridium] difficile',
        'Escherichia coli K-12',
        'Bacillus sp. 123',
        'Xanthomonas oryzae pv. oryzae',
        'Archaeoglobaceae',
        'Orchidaceae',
        'Protozoa',
        'Pterodactylus',
        'Mnemiopsis leidyi',
        'Pneumocystis jirovecii',
        'Gnathostomata',
        'Schistosoma mansoni',
      ];

      for (final name in diverseNames) {
        final ipa = phonemizeScientificNameToKittenIpa(name);
        expect(ipa, isNotEmpty, reason: 'Expected non-empty IPA for "$name"');
        expect(ipa, ipa.trim());
        _expectValidKittenIpa(ipa);
      }

      // Excessively long multi-word input truncates cleanly at word boundary.
      final longName = List.filled(
        60,
        'Staphylococcaceae Mycobacterium',
      ).join(' ');
      final truncated = phonemizeScientificNameToKittenIpa(longName);
      expect(truncated, isNotEmpty);
      expect(truncated.runes.length, lessThanOrEqualTo(380));
      expect(truncated, truncated.trim());
      expect(truncated.endsWith(' '), isFalse);
      _expectValidKittenIpa(truncated);

      // Excessively long single word still respects 380-rune hard cap.
      final singleGiantWord = 'a' * 500;
      final truncatedWord = phonemizeScientificNameToKittenIpa(singleGiantWord);
      expect(truncatedWord.runes.length, lessThanOrEqualTo(380));
      _expectValidKittenIpa(truncatedWord);
    });
  });
}
