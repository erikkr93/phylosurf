import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ncbi_taxonomy_explorer/data/dmp_parser.dart';
import 'package:ncbi_taxonomy_explorer/data/fuzzy_scorer.dart';
import 'package:ncbi_taxonomy_explorer/data/models.dart';
import 'package:ncbi_taxonomy_explorer/data/ncbi_sync_service.dart';
import 'package:ncbi_taxonomy_explorer/data/taxon_filter.dart';
import 'package:ncbi_taxonomy_explorer/data/taxonomy_database.dart';
import 'package:ncbi_taxonomy_explorer/state/search_worker.dart';
import 'package:path/path.dart' as p;

const _sampleNodesDmp = [
  '1\t|\t1\t|\tno rank\t|\t\t|\t8\t|',
  '131567\t|\t1\t|\tno rank\t|\t\t|\t8\t|',
  '2759\t|\t131567\t|\tsuperkingdom\t|\t\t|\t0\t|',
  '33208\t|\t2759\t|\tkingdom\t|\t\t|\t0\t|',
  '40674\t|\t33208\t|\tclass\t|\t\t|\t0\t|',
  '9604\t|\t40674\t|\tfamily\t|\t\t|\t0\t|',
  '9606\t|\t9604\t|\tspecies\t|\t\t|\t0\t|',
  '9598\t|\t9604\t|\tspecies\t|\t\t|\t0\t|',
  '9685\t|\t40674\t|\tspecies\t|\t\t|\t0\t|',
];

const _sampleNamesDmp = [
  '1\t|\troot\t|\t\t|\tscientific name\t|',
  '131567\t|\tcellular organisms\t|\t\t|\tscientific name\t|',
  '2759\t|\tEukaryota\t|\t\t|\tscientific name\t|',
  '33208\t|\tMetazoa\t|\t\t|\tscientific name\t|',
  '33208\t|\tanimals\t|\t\t|\tcommon name\t|',
  '40674\t|\tMammalia\t|\t\t|\tscientific name\t|',
  '40674\t|\tmammals\t|\t\t|\tgenbank common name\t|',
  '9604\t|\tHominidae\t|\t\t|\tscientific name\t|',
  '9606\t|\tHomo sapiens\t|\t\t|\tscientific name\t|',
  '9606\t|\thuman\t|\t\t|\tgenbank common name\t|',
  '9598\t|\tPan troglodytes\t|\t\t|\tscientific name\t|',
  '9598\t|\tchimpanzee\t|\t\t|\tgenbank common name\t|',
  '9685\t|\tFelis catus\t|\t\t|\tscientific name\t|',
  '9685\t|\tdomestic cat\t|\t\t|\tgenbank common name\t|',
  '9685\t|\tFelis silvestris catus\t|\t\t|\tsynonym\t|',
];

void main() {
  group('dmp_parser', () {
    test('parses nodes.dmp and names.dmp lines', () {
      final node = parseNodesLine('9606\t|\t9605\t|\tspecies\t|\t\t|\t0\t|');
      expect(node, isNotNull);
      expect(node!.taxId, 9606);
      expect(node.parentTaxId, 9605);
      expect(node.rank, 'species');

      final name = parseNamesLine(
        '9606\t|\tHomo sapiens\t|\t\t|\tscientific name\t|',
      );
      expect(name, isNotNull);
      expect(name!.taxId, 9606);
      expect(name.nameTxt, 'Homo sapiens');
      expect(name.nameClass, 'scientific name');

      expect(parseNodesLine(''), isNull);
      expect(parseNamesLine('bad line'), isNull);
    });
  });

  group('fuzzy_scorer', () {
    test('computes Damerau-Levenshtein and ranks exact > typo', () {
      expect(damerauLevenshtein('sapiens', 'sapens'), 1);
      expect(damerauLevenshtein('catus', 'ctaus'), 1);

      final exact = scoreFuzzyMatch(
        query: 'Homo sapiens',
        candidateName: 'Homo sapiens',
        nameClass: 'scientific name',
      );
      final typo = scoreFuzzyMatch(
        query: 'Homo sapens',
        candidateName: 'Homo sapiens',
        nameClass: 'scientific name',
      );
      expect(exact, greaterThan(typo));
      expect(typo, greaterThan(0.8));
    });
  });

  group('TaxonomyRepository (SQLite + FTS5)', () {
    late TaxonomyRepository repo;

    setUp(() {
      repo = TaxonomyRepository.openInMemory();
      final counts = TaxonomyRepository.populateFromLines(
        db: repo.db,
        nodesLines: _sampleNodesDmp,
        namesLines: _sampleNamesDmp,
        metadata: const {'etag': '"abc123"'},
      );
      expect(counts.nodeCount, _sampleNodesDmp.length);
      expect(counts.nameCount, _sampleNamesDmp.length);
    });

    tearDown(() => repo.close());

    test('browses children without root self-loop', () {
      final rootChildren = repo.getChildren(1);
      expect(rootChildren.map((n) => n.taxId), [131567]);

      final hominidaeChildren = repo.getChildren(9604);
      expect(
        hominidaeChildren.map((n) => n.scientificName),
        ['Homo sapiens', 'Pan troglodytes'],
      );
    });

    test('computes lineage via recursive CTE', () {
      final lineage = repo.getLineage(9606);
      expect(
        lineage.map((n) => n.taxId),
        [1, 131567, 2759, 33208, 40674, 9604, 9606],
      );
    });

    test('loads taxon details and status', () {
      final details = repo.getTaxonDetails(9685);
      expect(details, isNotNull);
      expect(details!.node.scientificName, 'Felis catus');
      expect(details.names.length, 3);

      final status = repo.getStatus();
      expect(status.nodeCount, _sampleNodesDmp.length);
      expect(status.etag, '"abc123"');
    });

    test('fuzzy searches scientific names, typos, and common names', () {
      final exact = repo.fuzzySearch('Homo sapiens');
      expect(exact.first.taxId, 9606);

      final typo = repo.fuzzySearch('Homo sapens');
      expect(typo, isNotEmpty);
      expect(typo.first.taxId, 9606);

      final common = repo.fuzzySearch('domestic cat', filter: NameFilter.common);
      expect(common.first.taxId, 9685);

      final sciOnly = repo.fuzzySearch('human', filter: NameFilter.scientific);
      expect(sciOnly.where((r) => r.taxId == 9606), isEmpty);
    });

    test('filters out non-specific taxa in tree and search', () {
      expect(isNonSpecificTaxonName('Candidatus Pelagibacter'), isTrue);
      expect(isNonSpecificTaxonName('Bacillus sp. 123'), isTrue);
      expect(isNonSpecificTaxonName('Fungi incertae sedis'), isTrue);
      expect(isNonSpecificTaxonName('unclassified Bacteria'), isTrue);
      expect(isNonSpecificTaxonName('Homo sapiens'), isFalse);

      final extraRepo = TaxonomyRepository.openInMemory();
      addTearDown(extraRepo.close);
      TaxonomyRepository.populateFromLines(
        db: extraRepo.db,
        nodesLines: const [
          '1\t|\t1\t|\tno rank\t|\t\t|\t8\t|',
          '10\t|\t1\t|\tspecies\t|\t\t|\t0\t|',
          '11\t|\t1\t|\tspecies\t|\t\t|\t0\t|',
          '12\t|\t1\t|\tno rank\t|\t\t|\t0\t|',
          '13\t|\t1\t|\tspecies\t|\t\t|\t0\t|',
        ],
        namesLines: const [
          '1\t|\troot\t|\t\t|\tscientific name\t|',
          '10\t|\tCandidatus Pelagibacter\t|\t\t|\tscientific name\t|',
          '11\t|\tBacillus sp. 123\t|\t\t|\tscientific name\t|',
          '12\t|\tFungi incertae sedis\t|\t\t|\tscientific name\t|',
          '13\t|\tBacillus subtilis\t|\t\t|\tscientific name\t|',
        ],
      );

      expect(extraRepo.getChildren(1, hideNonSpecific: false).length, 4);
      final filteredChildren = extraRepo.getChildren(1, hideNonSpecific: true);
      expect(filteredChildren.map((n) => n.scientificName), ['Bacillus subtilis']);

      final unfilteredSearch =
          extraRepo.fuzzySearch('Bacillus', hideNonSpecific: false);
      expect(
        unfilteredSearch.map((r) => r.scientificName),
        containsAll(['Bacillus sp. 123', 'Bacillus subtilis']),
      );

      final filteredSearch =
          extraRepo.fuzzySearch('Bacillus', hideNonSpecific: true);
      expect(filteredSearch.map((r) => r.scientificName), ['Bacillus subtilis']);
    });

    test('compactImport prunes non-specific leaves without orphaning children',
        () {
      final compactRepo = TaxonomyRepository.openInMemory();
      addTearDown(compactRepo.close);
      final counts = TaxonomyRepository.populateFromLines(
        db: compactRepo.db,
        compactImport: true,
        nodesLines: const [
          '1\t|\t1\t|\tno rank\t|\t\t|\t8\t|',
          '10\t|\t1\t|\tspecies\t|\t\t|\t0\t|',
          '20\t|\t1\t|\tno rank\t|\t\t|\t0\t|',
          '21\t|\t20\t|\tspecies\t|\t\t|\t0\t|',
        ],
        namesLines: const [
          '1\t|\troot\t|\t\t|\tscientific name\t|',
          '10\t|\tBacillus sp. 123\t|\t\t|\tscientific name\t|',
          '20\t|\tunclassified Bacteria\t|\t\t|\tscientific name\t|',
          '21\t|\tEscherichia coli\t|\t\t|\tscientific name\t|',
        ],
      );

      expect(counts.nodeCount, 3);
      expect(compactRepo.getNode(10), isNull);
      expect(compactRepo.getNode(20), isNotNull);
      expect(compactRepo.getLineage(21).map((n) => n.taxId), [1, 20, 21]);
    });

    test('hideSubspecies excludes everything below species in tree and search',
        () {
      final subRepo = TaxonomyRepository.openInMemory();
      addTearDown(subRepo.close);
      TaxonomyRepository.populateFromLines(
        db: subRepo.db,
        nodesLines: const [
          '1\t|\t1\t|\tno rank\t|\t\t|\t8\t|',
          '561\t|\t1\t|\tgenus\t|\t\t|\t0\t|',
          '562\t|\t561\t|\tspecies\t|\t\t|\t0\t|',
          '83333\t|\t562\t|\tno rank\t|\t\t|\t0\t|',
          '511145\t|\t83333\t|\tno rank\t|\t\t|\t0\t|',
          '83334\t|\t562\t|\tstrain\t|\t\t|\t0\t|',
        ],
        namesLines: const [
          '1\t|\troot\t|\t\t|\tscientific name\t|',
          '561\t|\tEscherichia\t|\t\t|\tscientific name\t|',
          '562\t|\tEscherichia coli\t|\t\t|\tscientific name\t|',
          '83333\t|\tEscherichia coli K-12\t|\t\t|\tscientific name\t|',
          '511145\t|\tEscherichia coli str. K-12 substr. MG1655\t|\t\t|\tscientific name\t|',
          '83334\t|\tEscherichia coli O157:H7\t|\t\t|\tscientific name\t|',
        ],
      );

      expect(subRepo.getChildren(562, hideSubspecies: false).length, 2);
      expect(subRepo.getChildren(562, hideSubspecies: true), isEmpty);
      expect(
        subRepo.getTaxonDetails(562, hideSubspecies: true)!.children,
        isEmpty,
      );

      final allResults =
          subRepo.fuzzySearch('Escherichia coli', hideSubspecies: false);
      expect(allResults.map((r) => r.taxId), containsAll([562, 83333, 511145, 83334]));

      final filteredResults =
          subRepo.fuzzySearch('Escherichia coli', hideSubspecies: true);
      expect(filteredResults.map((r) => r.taxId), [562, 561]);
    });

    test(
        'breaks equal fuzzy search scores by taxonomic rank (higher in tree first), including clades/no rank',
        () {
      final rankRepo = TaxonomyRepository.openInMemory();
      addTearDown(rankRepo.close);
      TaxonomyRepository.populateFromLines(
        db: rankRepo.db,
        nodesLines: const [
          '1\t|\t1\t|\tno rank\t|\t\t|\t8\t|',
          '2\t|\t1\t|\tsuperkingdom\t|\t\t|\t0\t|',
          '2759\t|\t1\t|\tdomain\t|\t\t|\t0\t|',
          '33208\t|\t2759\t|\tkingdom\t|\t\t|\t0\t|',
          '33213\t|\t33208\t|\tclade\t|\t\t|\t0\t|',
          '33511\t|\t33213\t|\tclade\t|\t\t|\t0\t|',
          '7711\t|\t33511\t|\tphylum\t|\t\t|\t0\t|',
          '40674\t|\t7711\t|\tclass\t|\t\t|\t0\t|',
          '9443\t|\t40674\t|\torder\t|\t\t|\t0\t|',
          '9604\t|\t9443\t|\tfamily\t|\t\t|\t0\t|',
          '186938\t|\t9604\t|\tgenus\t|\t\t|\t0\t|',
          '32281\t|\t186938\t|\tsubgenus\t|\t\t|\t0\t|',
          '9606\t|\t32281\t|\tspecies\t|\t\t|\t0\t|',
          '9607\t|\t9606\t|\tsubspecies\t|\t\t|\t0\t|',
          '9608\t|\t9606\t|\tno rank\t|\t\t|\t0\t|',
          '9609\t|\t9606\t|\tstrain\t|\t\t|\t0\t|',
        ],
        namesLines: const [
          '1\t|\troot\t|\t\t|\tscientific name\t|',
          // Exact homonym across superkingdom vs genus (both score 1.32).
          '2\t|\tBacteria\t|\t\t|\tscientific name\t|',
          '186938\t|\tBacteria\t|\t\t|\tscientific name\t|',
          // Exact homonym across genus vs subgenus.
          '186938\t|\tDrosophila\t|\t\t|\tsynonym\t|',
          '32281\t|\tDrosophila\t|\t\t|\tsynonym\t|',
          // Identical common name across many ranks (intentional reverse alphabetical names!).
          '2759\t|\tZetaDomain\t|\t\t|\tscientific name\t|',
          '33208\t|\tYpsilonKingdom\t|\t\t|\tscientific name\t|',
          '33213\t|\tXCladeShallow\t|\t\t|\tscientific name\t|',
          '33511\t|\tWCladeDeep\t|\t\t|\tscientific name\t|',
          '7711\t|\tVPhylum\t|\t\t|\tscientific name\t|',
          '40674\t|\tUClass\t|\t\t|\tscientific name\t|',
          '9443\t|\tTOrder\t|\t\t|\tscientific name\t|',
          '9604\t|\tSFamily\t|\t\t|\tscientific name\t|',
          '32281\t|\tRSubgenus\t|\t\t|\tscientific name\t|',
          '9606\t|\tASpecies\t|\t\t|\tscientific name\t|',
          '9607\t|\tASubspecies\t|\t\t|\tscientific name\t|',
          '9608\t|\tAUnrankedBelowSpecies\t|\t\t|\tscientific name\t|',
          '9609\t|\tAStrain\t|\t\t|\tscientific name\t|',
          '2759\t|\tsharedlabel\t|\t\t|\tcommon name\t|',
          '33208\t|\tsharedlabel\t|\t\t|\tcommon name\t|',
          '33213\t|\tsharedlabel\t|\t\t|\tcommon name\t|',
          '33511\t|\tsharedlabel\t|\t\t|\tcommon name\t|',
          '7711\t|\tsharedlabel\t|\t\t|\tcommon name\t|',
          '40674\t|\tsharedlabel\t|\t\t|\tcommon name\t|',
          '9443\t|\tsharedlabel\t|\t\t|\tcommon name\t|',
          '9604\t|\tsharedlabel\t|\t\t|\tcommon name\t|',
          '186938\t|\tsharedlabel\t|\t\t|\tcommon name\t|',
          '32281\t|\tsharedlabel\t|\t\t|\tcommon name\t|',
          '9606\t|\tsharedlabel\t|\t\t|\tcommon name\t|',
          '9607\t|\tsharedlabel\t|\t\t|\tcommon name\t|',
          '9608\t|\tsharedlabel\t|\t\t|\tcommon name\t|',
          '9609\t|\tsharedlabel\t|\t\t|\tcommon name\t|',
        ],
      );

      // 1) Homonym: superkingdom Bacteria (2) must beat genus Bacteria (186938).
      final bacteriaResults = rankRepo.fuzzySearch('Bacteria');
      expect(bacteriaResults.map((r) => r.taxId).toList(), [2, 186938]);

      // 2) Homonym: genus (186938) must beat subgenus (32281).
      final drosophilaResults = rankRepo.fuzzySearch('Drosophila');
      expect(drosophilaResults.map((r) => r.taxId).toList(), [186938, 32281]);

      // 3) All tied common-name matches sort strictly top-to-bottom by taxonomic rank,
      //    with unranked clades/no-rank positioned right below their nearest ranked ancestor.
      final sharedResults =
          rankRepo.fuzzySearch('sharedlabel', hideSubspecies: false);
      expect(sharedResults.map((r) => r.taxId).toList(), [
        2759, // domain
        33208, // kingdom
        33213, // clade (under kingdom, depth 3)
        33511, // clade (under kingdom, depth 4)
        7711, // phylum
        40674, // class
        9443, // order
        9604, // family
        186938, // genus
        32281, // subgenus
        9606, // species
        9608, // no rank (under species)
        9607, // subspecies
        9609, // strain
      ]);

      // 4) Higher fuzzy score still beats higher taxonomic rank.
      final exactSpecies = rankRepo.fuzzySearch('ASpecies');
      expect(exactSpecies.first.taxId, 9606);
    });

    test(
        'prefix search orders longer higher-rank names (family/genus) ahead of shorter lower-rank names (species/common)',
        () {
      final prefixRepo = TaxonomyRepository.openInMemory();
      addTearDown(prefixRepo.close);
      TaxonomyRepository.populateFromLines(
        db: prefixRepo.db,
        nodesLines: const [
          '1\t|\t1\t|\tno rank\t|\t\t|\t8\t|',
          '1617304\t|\t1\t|\tfamily\t|\t\t|\t0\t|',
          '1615607\t|\t1617304\t|\tgenus\t|\t\t|\t0\t|',
          '561\t|\t1\t|\tgenus\t|\t\t|\t0\t|',
          '2562891\t|\t561\t|\tspecies\t|\t\t|\t0\t|',
          '562\t|\t561\t|\tspecies\t|\t\t|\t0\t|',
          '282043\t|\t1\t|\tspecies\t|\t\t|\t0\t|',
          '310954\t|\t1\t|\tspecies\t|\t\t|\t0\t|',
        ],
        namesLines: const [
          '1\t|\troot\t|\t\t|\tscientific name\t|',
          '1617304\t|\tEscherbothriidae\t|\t\t|\tscientific name\t|',
          '1615607\t|\tEscherbothrium\t|\t\t|\tscientific name\t|',
          '561\t|\tEscherichia\t|\t\t|\tscientific name\t|',
          '2562891\t|\tEscherichia alba\t|\t\t|\tscientific name\t|',
          '562\t|\tEscherichia coli\t|\t\t|\tscientific name\t|',
          '282043\t|\tPolyommatus escheri\t|\t\t|\tscientific name\t|',
          "282043\t|\tEscher's blue\t|\t\t|\tgenbank common name\t|",
          '310954\t|\tAphyosemion etsamense\t|\t\t|\tscientific name\t|',
          "310954\t|\tEscherich's killi\t|\t\t|\tcommon name\t|",
        ],
      );

      final escherResults = prefixRepo.fuzzySearch('escher');
      expect(escherResults.map((r) => r.taxId).toList(), [
        1617304, // Escherbothriidae (family)
        1615607, // Escherbothrium (genus)
        561, // Escherichia (genus)
        2562891, // Escherichia alba (species)
        562, // Escherichia coli (species)
        282043, // Escher's blue (species, genbank common name)
        310954, // Escherich's killi (species, common name)
      ]);

      // Exact full-name match ("Escherichia") still wins #1 ahead of prefix matches.
      final exactGenus = prefixRepo.fuzzySearch('Escherichia');
      expect(exactGenus.first.taxId, 561);
    });

    test(
        'species-heavy genus does not truncate suprageneric order/family matches in prefix search',
        () {
      final heavyRepo = TaxonomyRepository.openInMemory();
      addTearDown(heavyRepo.close);

      final nodesLines = <String>[
        '1\t|\t1\t|\tno rank\t|\t\t|\t8\t|',
        '91347\t|\t1\t|\torder\t|\t\t|\t0\t|',
        '543\t|\t91347\t|\tfamily\t|\t\t|\t0\t|',
        '547\t|\t543\t|\tgenus\t|\t\t|\t0\t|',
        '354276\t|\t547\t|\tspecies group\t|\t\t|\t0\t|',
      ];
      final namesLines = <String>[
        '1\t|\troot\t|\t\t|\tscientific name\t|',
        '91347\t|\tEnterobacterales\t|\t\t|\tscientific name\t|',
        '543\t|\tEnterobacteriaceae\t|\t\t|\tscientific name\t|',
        '547\t|\tEnterobacter\t|\t\t|\tscientific name\t|',
        '354276\t|\tEnterobacter cloacae complex\t|\t\t|\tscientific name\t|',
      ];
      // Insert 400 "Enterobacter <species>" rows that sort alphabetically BEFORE
      // "Enterobacterales" and "Enterobacteriaceae" (because ' ' < 'a' < 'i').
      for (int i = 1000; i < 1400; i++) {
        nodesLines.add('$i\t|\t547\t|\tspecies\t|\t\t|\t0\t|');
        namesLines.add(
          '$i\t|\tEnterobacter species_$i\t|\t\t|\tscientific name\t|',
        );
      }

      TaxonomyRepository.populateFromLines(
        db: heavyRepo.db,
        nodesLines: nodesLines,
        namesLines: namesLines,
      );

      // Prefix "enterobact": Order -> Family -> Genus -> Species group!
      final prefixRes = heavyRepo.fuzzySearch('enterobact');
      expect(
        prefixRes.take(4).map((r) => r.taxId).toList(),
        [91347, 543, 547, 354276],
      );

      // Exact genus "enterobacter": Exact Genus #1, followed immediately by
      // binomial Enterobacter species (exact match to genus Latin word), then
      // Order -> Family -> Species group!
      final exactGenusRes = heavyRepo.fuzzySearch('enterobacter');
      expect(exactGenusRes.first.taxId, 547);
      expect(exactGenusRes[1].rank, 'species');
      expect(exactGenusRes[1].scientificName, startsWith('Enterobacter '));
      final orderIdx = exactGenusRes.indexWhere((r) => r.taxId == 91347);
      final familyIdx = exactGenusRes.indexWhere((r) => r.taxId == 543);
      // With 400 Enterobacter species and limit 40, the top 40 are Genus + 39 species;
      // verify with a smaller limit-fitting set below that order -> family follow species.
      expect(orderIdx, -1);
      expect(familyIdx, -1);
    });

    test(
        'prioritizes exact taxon name and exact binomial species words (genus or epithet) ahead of partial prefixes',
        () {
      final binomRepo = TaxonomyRepository.openInMemory();
      addTearDown(binomRepo.close);

      final nodesLines = <String>[
        '1\t|\t1\t|\tno rank\t|\t\t|\t8\t|',
        '91347\t|\t1\t|\torder\t|\t\t|\t0\t|',
        '543\t|\t91347\t|\tfamily\t|\t\t|\t0\t|',
        '547\t|\t543\t|\tgenus\t|\t\t|\t0\t|',
        '354276\t|\t547\t|\tspecies group\t|\t\t|\t0\t|',
        '550\t|\t547\t|\tspecies\t|\t\t|\t0\t|',
        '548\t|\t547\t|\tspecies\t|\t\t|\t0\t|',
        '2000\t|\t1\t|\torder\t|\t\t|\t0\t|',
        '562\t|\t1\t|\tspecies\t|\t\t|\t0\t|',
        '7227\t|\t1\t|\tspecies\t|\t\t|\t0\t|',
        '5478\t|\t1\t|\tspecies\t|\t\t|\t0\t|',
        '2711\t|\t1\t|\tspecies\t|\t\t|\t0\t|',
      ];
      final namesLines = <String>[
        '1\t|\troot\t|\t\t|\tscientific name\t|',
        '91347\t|\tEnterobacterales\t|\t\t|\tscientific name\t|',
        '543\t|\tEnterobacteriaceae\t|\t\t|\tscientific name\t|',
        '547\t|\tEnterobacter\t|\t\t|\tscientific name\t|',
        '354276\t|\tEnterobacter cloacae complex\t|\t\t|\tscientific name\t|',
        '550\t|\tEnterobacter cloacae\t|\t\t|\tscientific name\t|',
        '548\t|\tEnterobacter aerogenes\t|\t\t|\tscientific name\t|',
        '2000\t|\tColiiformes\t|\t\t|\tscientific name\t|',
        '562\t|\tEscherichia coli\t|\t\t|\tscientific name\t|',
        '7227\t|\tDrosophila (Sophophora) melanogaster\t|\t\t|\tscientific name\t|',
        '5478\t|\t[Candida] glabrata\t|\t\t|\tscientific name\t|',
        '2711\t|\tCitrus x sinensis\t|\t\t|\tscientific name\t|',
      ];
      // Add 60 "Colias ..." prefix decoys so Stage 1A exceeds limit 40 on "coli".
      for (int i = 3000; i < 3060; i++) {
        nodesLines.add('$i\t|\t1\t|\tspecies\t|\t\t|\t0\t|');
        namesLines.add('$i\t|\tColias decoy_$i\t|\t\t|\tscientific name\t|');
      }

      TaxonomyRepository.populateFromLines(
        db: binomRepo.db,
        nodesLines: nodesLines,
        namesLines: namesLines,
      );

      // "Enterobacter": exact genus -> binomial Enterobacter species -> order -> family -> species group.
      final exactEnterobacter = binomRepo.fuzzySearch('Enterobacter');
      expect(
        exactEnterobacter.map((r) => r.taxId).toList(),
        [547, 548, 550, 91347, 543, 354276],
      );

      // "Enterobact": NOT exact match to any taxon or species word -> order -> family -> genus -> species group -> species.
      final partialEnterobact = binomRepo.fuzzySearch('Enterobact');
      expect(
        partialEnterobact.map((r) => r.taxId).toList(),
        [91347, 543, 547, 354276, 548, 550],
      );

      // "coli" (2nd Latin word of Escherichia coli): Escherichia coli beats Coliiformes (order) despite 60 Colias prefix decoys!
      final coliRes = binomRepo.fuzzySearch('coli');
      expect(coliRes.first.taxId, 562);
      expect(coliRes[1].taxId, 2000);

      // Subgenus parens, brackets, and hybrid sign still resolve the two Latin words cleanly.
      expect(binomRepo.fuzzySearch('melanogaster').first.taxId, 7227);
      expect(binomRepo.fuzzySearch('glabrata').first.taxId, 5478);
      expect(binomRepo.fuzzySearch('sinensis').first.taxId, 2711);
    });

    test(
        'canonical genus typo outranks misspelled equivalent name prefix on species',
        () {
      final typoAliasRepo = TaxonomyRepository.openInMemory();
      addTearDown(typoAliasRepo.close);
      TaxonomyRepository.populateFromLines(
        db: typoAliasRepo.db,
        nodesLines: const [
          '1\t|\t1\t|\tno rank\t|\t\t|\t8\t|',
          '561\t|\t1\t|\tgenus\t|\t\t|\t0\t|',
          '562\t|\t561\t|\tspecies\t|\t\t|\t0\t|',
          '2930318\t|\t1\t|\tspecies\t|\t\t|\t0\t|',
        ],
        namesLines: const [
          '1\t|\troot\t|\t\t|\tscientific name\t|',
          '561\t|\tEscherichia\t|\t\t|\tscientific name\t|',
          '562\t|\tEscherichia coli\t|\t\t|\tscientific name\t|',
          '2930318\t|\tEscherichia phage P818\t|\t\t|\tscientific name\t|',
          '2930318\t|\tEschericha phage P818\t|\t\t|\tequivalent name\t|',
        ],
      );

      // Query "eschericha" (1-letter typo of Escherichia): genus Escherichia
      // must appear #1, NOT the misspelled equivalent name "Eschericha phage P818".
      final typoRes = typoAliasRepo.fuzzySearch('eschericha');
      expect(typoRes.first.taxId, 561);
      expect(typoRes[1].taxId, 562);

      // Exact query "Escherichia": genus #1, binomial species #2, 3-word phage #3.
      final exactRes = typoAliasRepo.fuzzySearch('Escherichia');
      expect(exactRes.map((r) => r.taxId).toList(), [561, 562, 2930318]);
    });
  });

  group('NcbiSyncService tar.gz extraction', () {
    test('streams only nodes.dmp and names.dmp from tar.gz', () async {
      final tempDir = await Directory.systemTemp.createTemp('tar_test_');
      try {
        final archive = Archive()
          ..addFile(
            ArchiveFile.bytes(
              'readme.txt',
              utf8.encode('ignored file'),
            ),
          )
          ..addFile(
            ArchiveFile.bytes(
              'nodes.dmp',
              utf8.encode('${_sampleNodesDmp.join('\n')}\n'),
            ),
          )
          ..addFile(
            ArchiveFile.bytes(
              'names.dmp',
              utf8.encode('${_sampleNamesDmp.join('\n')}\n'),
            ),
          );

        final tarBytes = TarEncoder().encode(archive);
        final gzBytes = GZipEncoder().encode(tarBytes);
        final tarGzFile = File(p.join(tempDir.path, 'test_taxdump.tar.gz'));
        await tarGzFile.writeAsBytes(gzBytes);

        final outDir = Directory(p.join(tempDir.path, 'out'))..createSync();
        final extracted = await extractDmpFilesFromTarGz(
          tarGzFile: tarGzFile,
          outputDir: outDir,
          targetNames: const {'nodes.dmp', 'names.dmp'},
        );

        expect(extracted.keys.toSet(), {'nodes.dmp', 'names.dmp'});
        expect(File(p.join(outDir.path, 'readme.txt')).existsSync(), isFalse);
        expect(
          await extracted['nodes.dmp']!.readAsString(),
          contains('9606'),
        );
      } finally {
        tempDir.deleteSync(recursive: true);
      }
    });
  });

  group('SearchWorker background isolate', () {
    test('runs fuzzy search off the main isolate and closes cleanly', () async {
      final tempDir = await Directory.systemTemp.createTemp('search_worker_');
      final dbPath = p.join(tempDir.path, 'taxonomy.db');
      final worker = SearchWorker();
      try {
        final repo = TaxonomyRepository.openFile(dbPath);
        TaxonomyRepository.populateFromLines(
          db: repo.db,
          nodesLines: _sampleNodesDmp,
          namesLines: _sampleNamesDmp,
        );
        repo.close();

        await worker.start(dbPath);
        final results = await worker.search(
          query: 'Homo sapens',
          filter: NameFilter.all,
          hideNonSpecific: true,
          hideSubspecies: true,
        );
        expect(results, isNotEmpty);
        expect(results.first.taxId, 9606);

        await worker.close();
        // Verify SQLite file handle was released on Windows.
        File(dbPath).deleteSync();
      } finally {
        await worker.close();
        if (tempDir.existsSync()) {
          tempDir.deleteSync(recursive: true);
        }
      }
    });
  });
}
