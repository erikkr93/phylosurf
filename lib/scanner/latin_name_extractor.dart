import 'ocr_models.dart';

/// Pure-Dart extractor that mines Latin scientific name candidates from OCR
/// text blocks before SQLite taxonomy lookup.
class LatinNameExtractor {
  const LatinNameExtractor._();

  static const int maxCandidatesPerFrame = 80;
  static const int _maxAbbreviatedExpansions = 3;

  static final RegExp _whitespacePattern = RegExp(r'\s+');
  static final RegExp _lineSplitPattern = RegExp(r'\r?\n');
  static final RegExp _digitPattern = RegExp(r'[0-9]');
  static final RegExp _urlPattern = RegExp(
    r'(?:^https?://|^http$|^www\.|^www$|\.(?:com|org|net|edu|gov)(?:\b|$))',
    caseSensitive: false,
  );
  static final RegExp _allCapsAcronymPattern = RegExp(r'^[A-Z\-]{2,}$');
  static final RegExp _uppercaseLetterPattern = RegExp(r'[A-Z]');

  static final RegExp _genusPattern = RegExp(r'^[A-Z][a-z]{2,}$');
  static final RegExp _bracketedGenusPattern = RegExp(r'^\[[A-Z][a-z]{2,}\]$');
  static final RegExp _epithetPattern = RegExp(r'^[a-z][a-z\-]{1,}[a-z]$');
  static final RegExp _initialWithDotPattern = RegExp(r'^[A-Z]\.$');
  static final RegExp _uninomialPattern = RegExp(r'^[A-Z][a-z]{3,}$');
  static final RegExp _bracketedUninomialPattern =
      RegExp(r'^\[[A-Z][a-z]{3,}\]$');

  static final RegExp _hyphenatedLineEndPattern = RegExp(r'^[A-Za-z]{3,}-$');
  static final RegExp _hyphenatedLineStartPattern = RegExp(r'^[a-z]{2,}$');

  static const Set<String> _curatedShortGenera = <String>{
    'Homo',
    'Pan',
    'Mus',
    'Sus',
    'Bos',
    'Zea',
    'Poa',
    'Boa',
  };

  static const Set<String> _preservedDotMarkersLower = <String>{
    'subsp.',
    'ssp.',
    'var.',
    'cf.',
    'aff.',
    'sp.',
    'spp.',
  };

  static const Map<String, String> _trinomialMarkerMap = <String, String>{
    'subsp.': 'subsp.',
    'ssp.': 'subsp.',
    'var.': 'var.',
    'f.': 'f.',
    'forma': 'f.',
  };

  static const List<String> _strongTaxonomicSuffixes = <String>[
    'bacterium',
    'viridae',
    'virales',
    'iformes',
    'mycetes',
    'phyceae',
    'opsida',
    'mycota',
    'bacter',
    'coccus',
    'vibrio',
    'aceae',
    'oidea',
    'phyta',
    'monas',
    'spira',
    'idae',
    'inae',
    'ales',
  ];

  /// English plurals ending in `-ales` that are not taxonomic orders.
  static const Set<String> _falseAlesWords = <String>{
    'whales',
    'scales',
    'tales',
    'males',
    'sales',
    'bales',
    'gales',
    'pales',
    'vales',
  };

  /// Sentence starters and signage headings rejected as the genus token of
  /// multi-word candidates (deliberately excludes valid genera such as `Cancer`,
  /// `Iris`, `Beta`, `Axis`, `Lima`).
  static const Set<String> _sentenceStarterStoplist = <String>{
    'the',
    'this',
    'that',
    'these',
    'those',
    'when',
    'where',
    'which',
    'while',
    'with',
    'from',
    'into',
    'over',
    'under',
    'after',
    'before',
    'between',
    'through',
    'during',
    'about',
    'against',
    'among',
    'around',
    'because',
    'however',
    'although',
    'therefore',
    'thus',
    'hence',
    'since',
    'such',
    'some',
    'many',
    'most',
    'more',
    'other',
    'another',
    'each',
    'every',
    'both',
    'neither',
    'either',
    'also',
    'here',
    'there',
    'table',
    'figure',
    'chapter',
    'section',
    'species',
    'genus',
    'family',
    'order',
    'class',
    'phylum',
    'kingdom',
    'domain',
    'clade',
    'common',
    'native',
    'found',
    'habitat',
    'range',
    'diet',
    'size',
    'weight',
    'length',
    'status',
    'notes',
    'see',
    'photo',
    'image',
    'credit',
    'source',
    'exhibit',
    'gallery',
    'and',
    'but',
    'for',
    'not',
    'all',
    'any',
    'few',
    'much',
    'only',
    'even',
    'just',
    'still',
    'well',
    'yet',
    'are',
    'was',
    'were',
    'has',
    'have',
    'had',
    'can',
    'may',
    'will',
    'would',
    'could',
    'should',
    'must',
    'might',
    'does',
    'did',
    'our',
    'your',
    'his',
    'her',
    'its',
    'their',
    'who',
    'what',
    'why',
    'how',
    'new',
    'old',
    'note',
    'map',
    'text',
    'page',
    'box',
    'key',
    'sign',
    'display',
    'panel',
    'label',
    'info',
    'fact',
    'facts',
    'name',
    'names',
    'date',
    'year',
    'time',
    'location',
    'distribution',
    'description',
    'biology',
    'ecology',
    'conservation',
    'taxonomy',
    'classification',
    'references',
    'acknowledgments',
    'abstract',
    'introduction',
    'methods',
    'results',
    'discussion',
    'conclusion',
    'appendix',
  };

  /// Common lowercase English words and nomenclatural terms that are never
  /// valid species or infraspecific epithets.
  static const Set<String> _nonEpithetStoplist = <String>{
    'and',
    'the',
    'for',
    'with',
    'from',
    'that',
    'this',
    'are',
    'was',
    'were',
    'has',
    'have',
    'had',
    'can',
    'may',
    'will',
    'not',
    'but',
    'into',
    'onto',
    'upon',
    'over',
    'under',
    'also',
    'only',
    'very',
    'more',
    'most',
    'some',
    'such',
    'than',
    'then',
    'when',
    'where',
    'which',
    'while',
    'who',
    'whose',
    'its',
    'their',
    'our',
    'your',
    'his',
    'her',
    'one',
    'two',
    'three',
    'four',
    'five',
    'six',
    'all',
    'any',
    'few',
    'new',
    'old',
    'big',
    'red',
    'see',
    'use',
    'used',
    'uses',
    'using',
    'live',
    'lives',
    'living',
    'found',
    'known',
    'called',
    'named',
    'grown',
    'made',
    'often',
    'usually',
    'mostly',
    'mainly',
    'widely',
    'highly',
    'closely',
    'related',
    'native',
    'endemic',
    'common',
    'rare',
    'wild',
    'human',
    'animal',
    'animals',
    'plant',
    'plants',
    'bird',
    'birds',
    'fish',
    'tree',
    'trees',
    'species',
    'genus',
    'family',
    'order',
    'class',
    'phylum',
    'kingdom',
    'taxon',
    'taxa',
    'group',
    'clade',
    'type',
    'form',
    'part',
    'area',
    'zone',
    'range',
    'size',
    'body',
    'head',
    'tail',
    'wing',
    'wings',
    'leaf',
    'leaves',
    'seed',
    'seeds',
    'root',
    'roots',
    'bark',
    'skin',
    'bone',
    'bones',
    'cell',
    'cells',
    'gene',
    'genes',
    'protein',
    'dna',
    'rna',
    // Nomenclatural qualifiers that should not double as epithets.
    'subsp',
    'ssp',
    'var',
    'spp',
    'forma',
    'nov',
    'comb',
    'emend',
    'sensu',
    'lato',
    'stricto',
    'nom',
    'nud',
    'incertae',
    'sedis',
    'candidatus',
    'bacterium',
    'bacteria',
    'strain',
    'isolate',
    'complex',
    'subgroup',
    'cluster',
    'lineage',
    // Additional ultra-common English connectors / adjectives.
    'these',
    'those',
    'about',
    'after',
    'before',
    'between',
    'through',
    'during',
    'without',
    'within',
    'because',
    'however',
    'could',
    'would',
    'should',
    'small',
    'large',
    'great',
    'other',
    'another',
    'several',
    'many',
    'much',
    'each',
    'every',
    'both',
    'either',
    'neither',
    'same',
    'different',
    'similar',
    'early',
    'first',
    'last',
    'next',
    'them',
    'they',
    'what',
    'still',
    'well',
    'here',
    'there',
    'near',
    'like',
    'including',
    'includes',
    'include',
    'contains',
    'contain',
    'occurs',
    'occur',
    'grows',
    'grow',
    'feeds',
    'feed',
  };

  /// Comprehensive common English, academic, and museum-signage stoplist for
  /// uninomials lacking a strong taxonomic suffix.
  static const Set<String> _uninomialStoplist = <String>{
    // Explicit prompt words & ambiguous homographs
    'cancer', 'iris', 'axis', 'beta', 'delta', 'alpha', 'gamma', 'data',
    'area', 'arena', 'lima', 'sole', 'pine', 'rose', 'lily', 'daisy',
    'violet', 'fern', 'moss', 'weed', 'grass', 'tree', 'bush', 'bird',
    'fish', 'frog', 'toad', 'snake', 'worm', 'bear', 'deer', 'wolf',
    'lion', 'tiger', 'seal', 'whale', 'shark', 'crab', 'wasp', 'moth',
    'flea', 'tick', 'mite', 'may', 'june', 'july', 'march', 'april',
    'august', 'monday', 'tuesday', 'wednesday', 'thursday', 'friday',
    'saturday', 'sunday', 'page', 'plan', 'part', 'form', 'type', 'case',
    'line', 'note', 'rate', 'role', 'side', 'site', 'size', 'term',
    'test', 'time', 'unit', 'view', 'work', 'year', 'zone', 'base',
    'media', 'index', 'model', 'value', 'group', 'state', 'level', 'point',
    'range', 'scale', 'stage', 'style', 'total', 'water', 'world', 'nature',
    'science', 'biology', 'museum', 'garden', 'forest', 'island', 'river',
    'ocean', 'mountain', 'north', 'south', 'east', 'west', 'central',
    'common', 'rare', 'wild', 'native', 'local', 'global', 'annual',
    'figure', 'table', 'plate', 'photo', 'image', 'source', 'author',
    'press', 'latin', 'greek', 'english', 'genus', 'species', 'family',
    'order', 'class', 'phylum', 'kingdom', 'domain', 'clade', 'taxon',
    'taxa', 'rank', 'name', 'names',
    // Common function words, pronouns, adverbs, verbs, and quantifiers
    'about', 'after', 'again', 'also', 'among', 'another', 'because',
    'before', 'between', 'both', 'could', 'during', 'each', 'early',
    'every', 'first', 'found', 'from', 'great', 'have', 'here', 'high',
    'however', 'into', 'large', 'last', 'later', 'less', 'like', 'long',
    'made', 'make', 'many', 'more', 'most', 'much', 'must', 'near',
    'never', 'next', 'none', 'only', 'other', 'over', 'same', 'several',
    'should', 'since', 'small', 'some', 'still', 'such', 'take', 'than',
    'that', 'their', 'them', 'then', 'there', 'these', 'they', 'this',
    'those', 'three', 'through', 'under', 'until', 'upon', 'used', 'using',
    'very', 'well', 'were', 'what', 'when', 'where', 'which', 'while',
    'with', 'within', 'without', 'would', 'your', 'against', 'already',
    'although', 'always', 'anything', 'anyone', 'anyway', 'around', 'away',
    'back', 'became', 'become', 'becomes', 'becoming', 'been', 'behind',
    'being', 'below', 'beside', 'besides', 'best', 'better', 'beyond',
    'called', 'came', 'cannot', 'come', 'comes', 'coming', 'does',
    'done', 'down', 'either', 'else', 'enough', 'even', 'ever', 'everyone',
    'everything', 'except', 'farther', 'fewer', 'five', 'following', 'former',
    'four', 'further', 'furthermore', 'gave', 'general', 'give', 'given',
    'gives', 'giving', 'goes', 'going', 'gone', 'good', 'grows', 'grown',
    'growing', 'half', 'hard', 'having', 'held', 'help', 'helps', 'helped',
    'hence', 'herself', 'himself', 'hold', 'holds', 'instead', 'itself',
    'just', 'keep', 'keeps', 'kept', 'kind', 'kinds', 'knew', 'know',
    'known', 'knows', 'largely', 'least', 'left', 'little', 'live',
    'lived', 'lives', 'living', 'look', 'looked', 'looking', 'looks',
    'mainly', 'makes', 'making', 'mean', 'meaning', 'means', 'meant',
    'might', 'moreover', 'mostly', 'move', 'moved', 'moves', 'moving',
    'myself', 'named', 'nearly', 'need', 'needed', 'needs', 'neither',
    'nine', 'nobody', 'nothing', 'nowhere', 'often', 'once', 'ones',
    'ours', 'ourselves', 'outside', 'perhaps', 'quite', 'rather', 'really',
    'remain', 'remained', 'remains', 'right', 'said', 'says', 'seem',
    'seemed', 'seems', 'seen', 'seldom', 'seven', 'shall', 'show', 'showed',
    'shown', 'shows', 'simply', 'slightly', 'someone', 'something',
    'sometimes', 'soon', 'taken', 'takes', 'taking', 'telling',
    'tells', 'thank', 'thanks', 'themselves', 'therefore', 'thing', 'things',
    'think', 'thinks', 'though', 'thought', 'thousand', 'thus', 'today',
    'together', 'told', 'tomorrow', 'took', 'toward', 'towards', 'turn',
    'turned', 'turns', 'twice', 'unless', 'unlike', 'usually', 'various',
    'want', 'wants', 'went', 'whatever', 'whenever', 'wherever', 'whether',
    'whom', 'whose', 'widely', 'will', 'wrote', 'yesterday',
    'yours', 'yourself', 'zero', 'eight', 'hundred', 'million', 'billion',
    // Academic, textbook, museum, signage, and habitat terms
    'abstract', 'acknowledgments', 'active', 'adult', 'adults', 'africa',
    'african', 'alpine', 'america', 'american', 'americas', 'anatomy',
    'ancient', 'animal', 'animals', 'antarctic', 'appendix', 'archive',
    'arctic', 'asia', 'asian', 'atlantic', 'australia', 'australian',
    'authors', 'average', 'bacteria', 'bacterium', 'bark', 'bases',
    'behavior', 'behaviour', 'biota', 'birth', 'blood', 'body', 'bone',
    'bones', 'brain', 'brazil', 'breed', 'breeding', 'breeds', 'bright',
    'british', 'bull', 'calf', 'canada', 'canadian', 'caption', 'card',
    'carp', 'cases', 'cause', 'caused', 'causes', 'cell', 'cells',
    'center', 'centre', 'chapter', 'chart', 'child', 'children', 'china',
    'chinese', 'cities', 'city', 'classes', 'click', 'climate', 'clinic',
    'closed', 'coastal', 'code', 'codes', 'cold', 'collection', 'college',
    'colony', 'color', 'colour', 'community', 'complete', 'conclusion',
    'conservation', 'contain', 'contained', 'containing', 'contains',
    'cool', 'copyright', 'countries', 'country', 'credit', 'credits',
    'crow', 'current', 'dark', 'date', 'days', 'death', 'december',
    'deep', 'department', 'depth', 'description', 'desert', 'develop',
    'developed', 'develops', 'diagram', 'diet', 'different', 'discussion',
    'display', 'distribution', 'double', 'dove', 'duck', 'earth', 'eastern',
    'ecology', 'ecosystem', 'edit', 'edition', 'editor', 'editors', 'eggs',
    'empty', 'endemic', 'england', 'environment', 'europe', 'european',
    'evolution', 'exhibit', 'exhibits', 'extinct', 'fact', 'facts', 'false',
    'fast', 'fauna', 'february', 'feed', 'feeding', 'feeds', 'female',
    'females', 'field', 'fields', 'figures', 'file', 'files', 'flock',
    'flora', 'flower', 'flowers', 'font', 'food', 'foods', 'forests',
    'forms', 'fossil', 'fossils', 'france', 'free', 'french', 'freshwater',
    'friend', 'friends', 'front', 'fruit', 'fruits', 'full', 'fungi',
    'fungus', 'future', 'gallery', 'gardens', 'gene', 'genes', 'genetics',
    'german', 'germany', 'goat', 'graph', 'graphs', 'groups', 'growth',
    'gull', 'habitat', 'habitats', 'hare', 'hawk', 'head', 'heart',
    'heat', 'heavy', 'height', 'herd', 'history', 'home', 'hospital',
    'host', 'hosts', 'hours', 'human', 'humans', 'hunt', 'hunting',
    'images', 'include', 'included', 'includes', 'including', 'india',
    'indian', 'info', 'information', 'inner', 'inside', 'institute',
    'international', 'introduction', 'islands', 'issue', 'issues', 'item',
    'items', 'january', 'journal', 'jungle', 'kidney', 'label', 'labels',
    'laboratory', 'lake', 'lakes', 'lamb', 'land', 'lark', 'leaf',
    'leaves', 'legend', 'length', 'levels', 'library', 'life', 'light',
    'lines', 'link', 'links', 'list', 'liver', 'location', 'lower',
    'lung', 'major', 'male', 'males', 'marine', 'meadow', 'mediterranean',
    'menu', 'methods', 'mexico', 'middle', 'migrate', 'migrates', 'minor',
    'minutes', 'modern', 'models', 'mole', 'month', 'months', 'morphology',
    'mountains', 'mule', 'muscle', 'museums', 'national', 'natural',
    'negative', 'nerve', 'nest', 'newt', 'northern', 'notes', 'november',
    'number', 'numbers', 'occur', 'occurred', 'occurring', 'occurs',
    'oceans', 'october', 'omega', 'open', 'orders', 'organ', 'organs',
    'origin', 'outer', 'pacific', 'pack', 'pages', 'pair', 'panel',
    'paper', 'papers', 'park', 'partial', 'parts', 'passive', 'people',
    'percent', 'person', 'photos', 'phylogeny', 'physiology', 'picture',
    'pictures', 'pike', 'plans', 'plant', 'plants', 'plates', 'play',
    'plays', 'points', 'pony', 'poor', 'population', 'populations',
    'positive', 'prairie', 'present', 'prey', 'primary', 'private',
    'produce', 'produced', 'produces', 'producing', 'protein', 'proteins',
    'public', 'rain', 'rainforest', 'ranges', 'ranks', 'rates', 'read',
    'reader', 'readers', 'reading', 'real', 'recent', 'reference',
    'references', 'region', 'regions', 'report', 'reports', 'research',
    'reserve', 'reserved', 'results', 'review', 'rich', 'rivers', 'rock',
    'rocks', 'roles', 'root', 'roots', 'salmon', 'sample', 'samples',
    'sand', 'savanna', 'scales', 'school', 'search', 'secondary',
    'seconds', 'section', 'sections', 'seed', 'seeds', 'september',
    'series', 'sheep', 'short', 'shrew', 'sides', 'sigma', 'sign',
    'signs', 'single', 'sites', 'skin', 'slow', 'slug', 'snail', 'snow',
    'soft', 'soil', 'sort', 'sorts', 'southern', 'spanish', 'special',
    'specific', 'specimen', 'specimens', 'speed', 'squid', 'stages',
    'standard', 'states', 'status', 'stem', 'step', 'steps', 'stone',
    'studies', 'study', 'styles', 'subtitle', 'summary', 'survey', 'swan',
    'swarm', 'tables', 'tail', 'tall', 'taxonomy', 'terms', 'terrestrial',
    'tests', 'text', 'theta', 'thick', 'thin', 'times', 'tissue', 'title',
    'tools', 'town', 'trees', 'triple', 'tropical', 'trout', 'true',
    'tuna', 'tundra', 'types', 'typical', 'united', 'units', 'university',
    'upper', 'user', 'users', 'values', 'versus', 'views', 'village',
    'virus', 'viruses', 'vole', 'volume', 'warm', 'week', 'weeks',
    'weight', 'western', 'wetland', 'wide', 'width', 'wind', 'wing',
    'wings', 'woman', 'women', 'wood', 'woodland', 'word', 'words',
    'works', 'wren', 'write', 'writes', 'written', 'years', 'young',
    'zeta', 'zones', 'kappa', 'lambda', 'epsilon',
  };

  /// Extracts prioritized, deduplicated Latin taxon candidates from [frame].
  static List<ScanCandidate> extract(
    OcrFrame frame, {
    required bool binomialsOnly,
    Set<String> knownGenera = const <String>{},
  }) {
    final normalizedKnownGenera = _normalizeKnownGenera(knownGenera);
    final frameGenera = <String>[];
    final frameGeneraLower = <String>{};

    final blockParagraphs = <List<List<_CleanedToken>>>[];
    for (final block in frame.blocks) {
      final paragraphs = _prepareBlockParagraphs(block);
      blockParagraphs.addAll(paragraphs);
      for (final paragraph in paragraphs) {
        for (final line in paragraph) {
          for (final tok in line) {
            if (tok.isRejected) continue;
            final genusWord = _extractGenusWordIfEligibleForFramePool(tok);
            if (genusWord != null &&
                frameGeneraLower.add(genusWord.toLowerCase())) {
              frameGenera.add(genusWord);
            }
          }
        }
      }
    }

    // Build ordered pool of candidate genera for abbreviated binomial expansion:
    // frame-local genera first, then session knownGenera.
    final combinedGenera = <String>[...frameGenera];
    final combinedLower = <String>{...frameGeneraLower};
    for (final genus in normalizedKnownGenera) {
      if (combinedLower.add(genus.toLowerCase())) {
        combinedGenera.add(genus);
      }
    }

    final deduped = <_CandidateKeyKind, _RankedCandidate>{};
    var orderCounter = 0;

    void addCandidate(ScanCandidate candidate) {
      final key = _CandidateKeyKind(candidate.candidateKey, candidate.kind);
      final existing = deduped[key];
      if (existing == null) {
        deduped[key] = _RankedCandidate(
          candidate: candidate,
          order: orderCounter++,
        );
      } else if (candidate.box.area > existing.candidate.box.area) {
        deduped[key] = _RankedCandidate(
          candidate: candidate,
          order: existing.order,
        );
      }
    }

    for (final paragraph in blockParagraphs) {
      // Flatten paragraph lines into a contiguous token sequence while
      // respecting sentence/clause punctuation boundaries.
      final tokens = <_CleanedToken>[
        for (final line in paragraph) ...line,
      ];
      if (tokens.isEmpty) continue;

      for (var i = 0; i < tokens.length; i++) {
        final t0 = tokens[i];
        if (t0.isRejected) continue;

        // 4-token trinomial: Genus + species + marker + epithet
        if (i + 3 < tokens.length &&
            !t0.breaksAfter &&
            !tokens[i + 1].breaksAfter &&
            !tokens[i + 2].breaksAfter) {
          final t1 = tokens[i + 1];
          final t2 = tokens[i + 2];
          final t3 = tokens[i + 3];
          if (!t1.isRejected && !t2.isRejected && !t3.isRejected) {
            final normalizedMarker = _normalizeTrinomialMarker(t2.clean);
            if (normalizedMarker != null &&
                _isValidGenusToken(t0.clean) &&
                _isValidEpithet(t1.clean) &&
                _isValidEpithet(t3.clean)) {
              final lookup =
                  '${t0.clean} ${t1.clean} $normalizedMarker ${t3.clean}';
              final raw = '${t0.raw} ${t1.raw} ${t2.raw} ${t3.raw}';
              final box = t0.box.union(t1.box).union(t2.box).union(t3.box);
              addCandidate(
                ScanCandidate(
                  candidateKey: lookup.toLowerCase(),
                  lookupText: lookup,
                  rawText: raw,
                  kind: ScanCandidateKind.trinomial,
                  box: box,
                ),
              );
            }
          }
        }

        // 3-token window: trinomial OR hybrid (`Genus × species` / `Genus x species`)
        if (i + 2 < tokens.length &&
            !t0.breaksAfter &&
            !tokens[i + 1].breaksAfter) {
          final t1 = tokens[i + 1];
          final t2 = tokens[i + 2];
          if (!t1.isRejected && !t2.isRejected) {
            if (_isValidGenusToken(t0.clean) &&
                (t1.clean == '×' || t1.clean == 'x') &&
                _isValidEpithet(t2.clean)) {
              final lookup = '${t0.clean} x ${t2.clean}';
              final raw = '${t0.raw} ${t1.raw} ${t2.raw}';
              final box = t0.box.union(t1.box).union(t2.box);
              addCandidate(
                ScanCandidate(
                  candidateKey: lookup.toLowerCase(),
                  lookupText: lookup,
                  rawText: raw,
                  kind: ScanCandidateKind.binomial,
                  box: box,
                ),
              );
            } else if (_isValidGenusToken(t0.clean) &&
                _isValidEpithet(t1.clean) &&
                _isValidEpithet(t2.clean)) {
              final lookup = '${t0.clean} ${t1.clean} ${t2.clean}';
              final raw = '${t0.raw} ${t1.raw} ${t2.raw}';
              final box = t0.box.union(t1.box).union(t2.box);
              addCandidate(
                ScanCandidate(
                  candidateKey: lookup.toLowerCase(),
                  lookupText: lookup,
                  rawText: raw,
                  kind: ScanCandidateKind.trinomial,
                  box: box,
                ),
              );
            }
          }
        }

        // 2-token window: binomial OR abbreviated binomial
        if (i + 1 < tokens.length && !t0.breaksAfter) {
          final t1 = tokens[i + 1];
          if (!t1.isRejected) {
            if (_isValidGenusToken(t0.clean) && _isValidEpithet(t1.clean)) {
              final lookup = '${t0.clean} ${t1.clean}';
              final raw = '${t0.raw} ${t1.raw}';
              final box = t0.box.union(t1.box);
              addCandidate(
                ScanCandidate(
                  candidateKey: lookup.toLowerCase(),
                  lookupText: lookup,
                  rawText: raw,
                  kind: ScanCandidateKind.binomial,
                  box: box,
                ),
              );
            } else if (_initialWithDotPattern.hasMatch(t0.clean) &&
                _isValidEpithet(t1.clean)) {
              final initial = t0.clean.substring(0, 1);
              final epithet = t1.clean;
              final raw = '${t0.raw} ${t1.raw}';
              final box = t0.box.union(t1.box);

              var expandedCount = 0;
              for (final genus in combinedGenera) {
                if (genus.startsWith(initial)) {
                  final expandedLookup = '$genus $epithet';
                  addCandidate(
                    ScanCandidate(
                      candidateKey: expandedLookup.toLowerCase(),
                      lookupText: expandedLookup,
                      rawText: raw,
                      kind: ScanCandidateKind.binomial,
                      box: box,
                    ),
                  );
                  expandedCount++;
                  if (expandedCount >= _maxAbbreviatedExpansions) break;
                }
              }

              final abbrevLookup = '$initial. $epithet';
              addCandidate(
                ScanCandidate(
                  candidateKey: abbrevLookup.toLowerCase(),
                  lookupText: abbrevLookup,
                  rawText: raw,
                  kind: ScanCandidateKind.abbreviatedBinomial,
                  box: box,
                  abbreviatedInitial: initial,
                  abbreviatedEpithet: epithet,
                ),
              );
            }
          }
        }

        // 1-token uninomial (always emitted alongside overlapping multi-token
        // candidates unless binomialsOnly is true).
        if (!binomialsOnly && _isValidUninomialShape(t0.clean)) {
          final wordForChecks = _stripBrackets(t0.clean);
          final strongSuffix = hasStrongTaxonomicSuffix(wordForChecks);
          final lower = wordForChecks.toLowerCase();
          if (strongSuffix ||
              (!_sentenceStarterStoplist.contains(lower) &&
                  !_uninomialStoplist.contains(lower))) {
            addCandidate(
              ScanCandidate(
                candidateKey: t0.clean.toLowerCase(),
                lookupText: t0.clean,
                rawText: t0.raw,
                kind: ScanCandidateKind.uninomial,
                box: t0.box,
                hasStrongTaxonomicSuffix: strongSuffix,
              ),
            );
          }
        }
      }
    }

    final ranked = deduped.values.toList(growable: false)
      ..sort((a, b) {
        final prioDiff = _priorityOf(a.candidate) - _priorityOf(b.candidate);
        if (prioDiff != 0) return prioDiff;
        return a.order - b.order;
      });

    if (ranked.length <= maxCandidatesPerFrame) {
      return ranked.map((r) => r.candidate).toList(growable: false);
    }
    return ranked
        .take(maxCandidatesPerFrame)
        .map((r) => r.candidate)
        .toList(growable: false);
  }

  /// Returns `true` if [word] ends with a high-confidence biological rank or
  /// microbial genus suffix (requires a stem of at least 2 characters).
  static bool hasStrongTaxonomicSuffix(String word) {
    final lower = _stripBrackets(word).toLowerCase();
    if (_falseAlesWords.contains(lower)) return false;
    for (final suffix in _strongTaxonomicSuffixes) {
      if (lower.length >= suffix.length + 2 && lower.endsWith(suffix)) {
        return true;
      }
    }
    return false;
  }

  static int _priorityOf(ScanCandidate c) {
    switch (c.kind) {
      case ScanCandidateKind.trinomial:
        return 0;
      case ScanCandidateKind.binomial:
        return 1;
      case ScanCandidateKind.abbreviatedBinomial:
        return 2;
      case ScanCandidateKind.uninomial:
        return c.hasStrongTaxonomicSuffix ? 3 : 4;
    }
  }

  static List<String> _normalizeKnownGenera(Set<String> knownGenera) {
    final out = <String>[];
    final seen = <String>{};
    for (final raw in knownGenera) {
      var s = _stripBrackets(raw.trim());
      if (s.length < 3) continue;
      s = '${s[0].toUpperCase()}${s.substring(1).toLowerCase()}';
      if (!_genusPattern.hasMatch(s)) continue;
      if (seen.add(s.toLowerCase())) {
        out.add(s);
      }
    }
    return out;
  }

  static String? _extractGenusWordIfEligibleForFramePool(_CleanedToken tok) {
    final word = _stripBrackets(tok.clean);
    if (!_genusPattern.hasMatch(word)) return null;
    final lower = word.toLowerCase();
    if (_sentenceStarterStoplist.contains(lower)) return null;
    if (!hasStrongTaxonomicSuffix(word) && _uninomialStoplist.contains(lower)) {
      return null;
    }
    return word;
  }

  static List<List<List<_CleanedToken>>> _prepareBlockParagraphs(
    OcrTextBlock block,
  ) {
    final rawLines = _extractRawLines(block);
    final paragraphs = <List<List<_RawToken>>>[];
    var currentParagraph = <List<_RawToken>>[];

    for (final rawLine in rawLines) {
      if (rawLine.isEmpty) {
        if (currentParagraph.isNotEmpty) {
          paragraphs.add(currentParagraph);
          currentParagraph = <List<_RawToken>>[];
        }
      } else {
        currentParagraph.add(rawLine);
      }
    }
    if (currentParagraph.isNotEmpty) {
      paragraphs.add(currentParagraph);
    }

    final result = <List<List<_CleanedToken>>>[];
    for (final para in paragraphs) {
      final mergedRawLines = _mergeEndOfLineHyphenations(para);
      final cleanedLines = <List<_CleanedToken>>[];
      for (final line in mergedRawLines) {
        final cleaned = <_CleanedToken>[
          for (final rt in line) _cleanToken(rt.text, rt.box),
        ];
        if (cleaned.isNotEmpty) {
          cleanedLines.add(cleaned);
        }
      }
      if (cleanedLines.isNotEmpty) {
        result.add(cleanedLines);
      }
    }
    return result;
  }

  static List<List<_RawToken>> _extractRawLines(OcrTextBlock block) {
    final out = <List<_RawToken>>[];
    if (block.lines.isEmpty) {
      final textLines = block.text.split(_lineSplitPattern);
      for (final textLine in textLines) {
        final trimmed = textLine.trim();
        if (trimmed.isEmpty) {
          out.add(const <_RawToken>[]);
        } else {
          out.add([
            for (final part in trimmed.split(_whitespacePattern))
              if (part.isNotEmpty) _RawToken(text: part, box: block.box),
          ]);
        }
      }
      return out;
    }

    for (final line in block.lines) {
      if (line.tokens.isEmpty) {
        final trimmed = line.text.trim();
        if (trimmed.isEmpty) {
          out.add(const <_RawToken>[]);
        } else {
          out.add([
            for (final part in trimmed.split(_whitespacePattern))
              if (part.isNotEmpty) _RawToken(text: part, box: line.box),
          ]);
        }
      } else {
        final row = <_RawToken>[];
        for (final tok in line.tokens) {
          final trimmed = tok.text.trim();
          if (trimmed.isEmpty) continue;
          for (final part in trimmed.split(_whitespacePattern)) {
            if (part.isNotEmpty) {
              row.add(_RawToken(text: part, box: tok.box));
            }
          }
        }
        out.add(row);
      }
    }
    return out;
  }

  /// Merges simple end-of-line hyphenation when line `i` ends with
  /// `^[A-Za-z]{3,}-$` (excluding ALL-CAPS prefixes) and line `i + 1` starts with
  /// `^[a-z]{2,}$` (after trailing punctuation stripping).
  static List<List<_RawToken>> _mergeEndOfLineHyphenations(
    List<List<_RawToken>> lines,
  ) {
    final mutable = [
      for (final line in lines) List<_RawToken>.from(line),
    ];

    var i = 0;
    while (i + 1 < mutable.length) {
      final lineA = mutable[i];
      if (lineA.isEmpty) {
        i++;
        continue;
      }

      var nextIdx = i + 1;
      while (nextIdx < mutable.length && mutable[nextIdx].isEmpty) {
        nextIdx++;
      }
      if (nextIdx >= mutable.length) break;

      final lineB = mutable[nextIdx];
      final lastA = lineA.last;
      final firstB = lineB.first;

      final normA = _stripLeadingWrappers(_normalizeTypo(lastA.text));
      final normBFull = _normalizeTypo(firstB.text);
      final normBStem = _stripTrailingPunctAndWrappers(normBFull);

      final isAllCapsPrefix = normA.length >= 2 &&
          normA.substring(0, normA.length - 1) ==
              normA.substring(0, normA.length - 1).toUpperCase();

      if (!isAllCapsPrefix &&
          _hyphenatedLineEndPattern.hasMatch(normA) &&
          _hyphenatedLineStartPattern.hasMatch(normBStem)) {
        final leadingOfA = _leadingWrappersOf(_normalizeTypo(lastA.text));
        final stemA = normA.substring(0, normA.length - 1);
        final mergedText = '$leadingOfA$stemA$normBFull';
        lineA[lineA.length - 1] = _RawToken(
          text: mergedText,
          box: lastA.box.union(firstB.box),
        );
        lineB.removeAt(0);
        if (lineB.isEmpty) {
          mutable.removeAt(nextIdx);
          continue;
        }
      }
      i++;
    }

    return mutable;
  }

  static String _normalizeTypo(String s) {
    return s
        .replaceAll('\u00AD', '')
        .replaceAll('\uFB00', 'ff')
        .replaceAll('\uFB01', 'fi')
        .replaceAll('\uFB02', 'fl')
        .replaceAll('\uFB03', 'ffi')
        .replaceAll('\uFB04', 'ffl')
        .trim();
  }

  static String _leadingWrappersOf(String s) {
    var idx = 0;
    while (idx < s.length && '"\'“”‘’({['.contains(s[idx])) {
      idx++;
    }
    return s.substring(0, idx);
  }

  static String _stripLeadingWrappers(String s) {
    var idx = 0;
    while (idx < s.length && '"\'“”‘’({['.contains(s[idx])) {
      idx++;
    }
    return s.substring(idx);
  }

  static String _stripTrailingPunctAndWrappers(String s) {
    var end = s.length;
    while (end > 0 && '"\'“”‘’)}],;:?!.'.contains(s[end - 1])) {
      end--;
    }
    return s.substring(0, end);
  }

  static _CleanedToken _cleanToken(String rawText, NormalizedRect box) {
    var s = _normalizeTypo(rawText);
    if (s.isEmpty) {
      return _CleanedToken.rejected(raw: rawText, box: box);
    }

    if (s == '×') {
      return _CleanedToken(
        raw: rawText,
        clean: '×',
        box: box,
        breaksAfter: false,
        isRejected: false,
      );
    }

    if (_digitPattern.hasMatch(s) ||
        s.contains('@') ||
        s.contains('/') ||
        _urlPattern.hasMatch(s)) {
      return _CleanedToken.rejected(raw: rawText, box: box);
    }

    var breaksAfter = false;
    var changed = true;
    while (changed && s.isNotEmpty) {
      changed = false;

      if ('"\'“”‘’({'.contains(s[0])) {
        s = s.substring(1);
        changed = true;
        continue;
      }

      if ('"\'“”‘’)}'.contains(s[s.length - 1])) {
        s = s.substring(0, s.length - 1);
        changed = true;
        continue;
      }

      if (',;:?!'.contains(s[s.length - 1])) {
        s = s.substring(0, s.length - 1);
        breaksAfter = true;
        changed = true;
        continue;
      }

      if (!_bracketedGenusPattern.hasMatch(s)) {
        if (s.startsWith('[')) {
          s = s.substring(1);
          changed = true;
          continue;
        }
        if (s.endsWith(']')) {
          s = s.substring(0, s.length - 1);
          changed = true;
          continue;
        }
      }

      if (s.endsWith('.')) {
        if (_initialWithDotPattern.hasMatch(s)) {
          // Preserve period on single uppercase initial (`E.`, `S.`, `C.`).
        } else if (s == 'f.') {
          // Preserve period on forma rank marker (`f.`).
        } else if (_preservedDotMarkersLower.contains(s.toLowerCase())) {
          s = s.toLowerCase();
        } else {
          s = s.substring(0, s.length - 1);
          breaksAfter = true;
          changed = true;
          continue;
        }
      }
    }

    if (s.isEmpty) {
      return _CleanedToken.rejected(raw: rawText, box: box);
    }

    // Reject ALL-CAPS acronyms (2+ uppercase letters, no lowercase).
    if (_allCapsAcronymPattern.hasMatch(s) &&
        _uppercaseLetterPattern.allMatches(s).length >= 2) {
      return _CleanedToken.rejected(raw: rawText, box: box);
    }

    return _CleanedToken(
      raw: rawText,
      clean: s,
      box: box,
      breaksAfter: breaksAfter,
      isRejected: false,
    );
  }

  static bool _isValidGenusToken(String clean) {
    if (!_genusPattern.hasMatch(clean) &&
        !_bracketedGenusPattern.hasMatch(clean)) {
      return false;
    }
    final stripped = _stripBrackets(clean).toLowerCase();
    return !_sentenceStarterStoplist.contains(stripped);
  }

  static bool _isValidEpithet(String clean) {
    if (!_epithetPattern.hasMatch(clean)) return false;
    return !_nonEpithetStoplist.contains(clean);
  }

  static bool _isValidUninomialShape(String clean) {
    if (_uninomialPattern.hasMatch(clean) ||
        _bracketedUninomialPattern.hasMatch(clean)) {
      return true;
    }
    return _curatedShortGenera.contains(_stripBrackets(clean));
  }

  static String? _normalizeTrinomialMarker(String clean) {
    if (clean == 'f.') return 'f.';
    return _trinomialMarkerMap[clean.toLowerCase()];
  }

  static String _stripBrackets(String word) {
    if (word.length >= 2 && word.startsWith('[') && word.endsWith(']')) {
      return word.substring(1, word.length - 1);
    }
    return word;
  }
}

class _RawToken {
  const _RawToken({
    required this.text,
    required this.box,
  });

  final String text;
  final NormalizedRect box;
}

class _CleanedToken {
  const _CleanedToken({
    required this.raw,
    required this.clean,
    required this.box,
    required this.breaksAfter,
    required this.isRejected,
  });

  const _CleanedToken.rejected({
    required this.raw,
    required this.box,
  })  : clean = '',
        breaksAfter = true,
        isRejected = true;

  final String raw;
  final String clean;
  final NormalizedRect box;
  final bool breaksAfter;
  final bool isRejected;
}

class _CandidateKeyKind {
  const _CandidateKeyKind(this.candidateKey, this.kind);

  final String candidateKey;
  final ScanCandidateKind kind;

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is _CandidateKeyKind &&
            candidateKey == other.candidateKey &&
            kind == other.kind;
  }

  @override
  int get hashCode => Object.hash(candidateKey, kind);
}

class _RankedCandidate {
  const _RankedCandidate({
    required this.candidate,
    required this.order,
  });

  final ScanCandidate candidate;
  final int order;
}
