import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:ncbi_taxonomy_explorer/data/models.dart';
import 'package:ncbi_taxonomy_explorer/data/taxonomy_database.dart';
import 'package:ncbi_taxonomy_explorer/services/user_preferences_store.dart';
import 'package:ncbi_taxonomy_explorer/state/taxonomy_controller.dart';
import 'package:ncbi_taxonomy_explorer/utils/external_links.dart';
import 'package:path/path.dart' as p;

void main() {
  group('UserPreferencesStore', () {
    late Directory tempDir;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('phylosurf_prefs_test_');
    });

    tearDown(() async {
      if (tempDir.existsSync()) {
        await tempDir.delete(recursive: true);
      }
    });

    test('persists bookmarks, recents, and preferredVoiceModelId to JSON',
        () async {
      final store = UserPreferencesStore(
        baseDirProvider: () async => tempDir,
      );

      final initial = await store.load();
      expect(initial.bookmarks, isEmpty);
      expect(initial.recents, isEmpty);
      expect(initial.preferredVoiceModelId, isNull);

      const saved = UserPreferences(
        bookmarks: [
          SavedTaxon(
            taxId: 9606,
            scientificName: 'Homo sapiens',
            rank: 'species',
            commonName: 'human',
          ),
        ],
        recents: [
          SavedTaxon(
            taxId: 562,
            scientificName: 'Escherichia coli',
            rank: 'species',
          ),
        ],
        preferredVoiceModelId: 'kitten-nano-en-v0_8-int8',
      );
      await store.save(saved);

      final reloaded = await store.load();
      expect(reloaded.bookmarks, saved.bookmarks);
      expect(reloaded.recents, saved.recents);
      expect(reloaded.preferredVoiceModelId, 'kitten-nano-en-v0_8-int8');
    });

    test('persists v1.3 desktop & filter preferences and migrates legacy JSON',
        () async {
      final store = UserPreferencesStore(
        baseDirProvider: () async => tempDir,
      );

      // Legacy v1.2 JSON missing the new fields should fall back to defaults.
      final prefsFile = File(p.join(tempDir.path, 'user_prefs.json'));
      await prefsFile.writeAsString(
        '{"bookmarks":[],"recents":[],"preferredVoiceModelId":"kitten-nano-en-v0_8-fp32"}',
      );
      final migrated = await store.load();
      expect(migrated.hideNonSpecific, isTrue);
      expect(migrated.hideSubspecies, isTrue);
      expect(migrated.nameFilter, NameFilter.all);
      expect(migrated.desktopTreePaneWidth, isNull);
      expect(migrated.treeGrabPanEnabled, isTrue);
      expect(migrated.treeAutoFollowHorizontal, isTrue);

      // Round-trip all v1.3 preference fields.
      final updated = migrated.copyWith(
        hideNonSpecific: false,
        hideSubspecies: false,
        nameFilter: NameFilter.common,
        desktopTreePaneWidth: 460.0,
        treeGrabPanEnabled: false,
        treeAutoFollowHorizontal: false,
      );
      await store.save(updated);

      final reloaded = await store.load();
      expect(reloaded.hideNonSpecific, isFalse);
      expect(reloaded.hideSubspecies, isFalse);
      expect(reloaded.nameFilter, NameFilter.common);
      expect(reloaded.desktopTreePaneWidth, 460.0);
      expect(reloaded.treeGrabPanEnabled, isFalse);
      expect(reloaded.treeAutoFollowHorizontal, isFalse);
    });

    test('handles corrupt JSON gracefully by returning defaults', () async {
      final prefsFile = File(p.join(tempDir.path, 'user_prefs.json'));
      await prefsFile.writeAsString('{not valid json');

      final store = UserPreferencesStore(
        baseDirProvider: () async => tempDir,
      );
      final loaded = await store.load();
      expect(loaded.bookmarks, isEmpty);
      expect(loaded.recents, isEmpty);
      expect(loaded.preferredVoiceModelId, isNull);
    });
  });

  group('TaxonomyController v1.3 QoL APIs', () {
    test(
      'tracks bookmarks, recents (deduped & root-excluded), visibleTreeRows, collapseAll, and compactImport status',
      () async {
        final repo = TaxonomyRepository.openInMemory();
        TaxonomyRepository.populateFromLines(
          db: repo.db,
          compactImport: true,
          nodesLines: const [
            '1\t|\t1\t|\tno rank\t|\t\t|\t8\t|',
            '2\t|\t1\t|\tsuperkingdom\t|\t\t|\t0\t|',
            '561\t|\t2\t|\tgenus\t|\t\t|\t0\t|',
            '562\t|\t561\t|\tspecies\t|\t\t|\t0\t|',
          ],
          namesLines: const [
            '1\t|\troot\t|\t\t|\tscientific name\t|',
            '2\t|\tBacteria\t|\t\t|\tscientific name\t|',
            '561\t|\tEscherichia\t|\t\t|\tscientific name\t|',
            '562\t|\tEscherichia coli\t|\t\t|\tscientific name\t|',
            '562\t|\tE. coli\t|\t\t|\tcommon name\t|',
          ],
        );

        final controller = TaxonomyController(repository: repo);
        addTearDown(controller.dispose);
        await controller.init();

        expect(controller.isCompactDatabase, isTrue);
        expect(controller.visibleTreeRows.map((r) => r.$1.taxId), [1, 2]);
        expect(controller.recents, isEmpty);

        // Reveal E. coli without clearing search query.
        controller.setQuery('coli');
        controller.revealTaxon(562, clearSearch: false);
        expect(controller.query, 'coli');
        expect(
          controller.visibleTreeRows.map((r) => r.$1.taxId),
          [1, 2, 561, 562],
        );
        expect(controller.recents.map((r) => r.taxId), [562]);
        expect(controller.recents.first.commonName, 'E. coli');

        // Selecting root does not pollute recents.
        controller.selectTaxon(1);
        expect(controller.recents.map((r) => r.taxId), [562]);

        // Bookmarks toggle cleanly.
        final ecoliNode = controller.nodeCache[562]!;
        expect(controller.isBookmarked(562), isFalse);
        controller.toggleBookmark(ecoliNode, commonName: 'E. coli');
        expect(controller.isBookmarked(562), isTrue);
        expect(controller.bookmarks.single.taxId, 562);
        controller.toggleBookmark(ecoliNode);
        expect(controller.isBookmarked(562), isFalse);

        // Collapse all collapses back to root + immediate children.
        controller.collapseAll();
        expect(controller.expandedIds, {1});
        expect(controller.visibleTreeRows.map((r) => r.$1.taxId), [1, 2]);

        controller.clearRecents();
        expect(controller.recents, isEmpty);
      },
    );

    test(
      'supports subtree hoisting, cached depth/index metrics, subtree/sibling collapse, history peek, and debounced selection recording',
      () async {
        final tempDir =
            await Directory.systemTemp.createTemp('phylosurf_ctrl_prefs_');
        addTearDown(() async {
          await Future<void>.delayed(const Duration(milliseconds: 50));
          if (tempDir.existsSync()) {
            try {
              await tempDir.delete(recursive: true);
            } catch (_) {}
          }
        });
        final prefsStore = UserPreferencesStore(
          baseDirProvider: () async => tempDir,
        );

        final repo = TaxonomyRepository.openInMemory();
        TaxonomyRepository.populateFromLines(
          db: repo.db,
          nodesLines: const [
            '1\t|\t1\t|\tno rank\t|\t\t|\t8\t|',
            '2\t|\t1\t|\tsuperkingdom\t|\t\t|\t0\t|',
            '2759\t|\t1\t|\tsuperkingdom\t|\t\t|\t0\t|',
            '561\t|\t2\t|\tgenus\t|\t\t|\t0\t|',
            '562\t|\t561\t|\tspecies\t|\t\t|\t0\t|',
            '9605\t|\t2759\t|\tgenus\t|\t\t|\t0\t|',
            '9606\t|\t9605\t|\tspecies\t|\t\t|\t0\t|',
          ],
          namesLines: const [
            '1\t|\troot\t|\t\t|\tscientific name\t|',
            '2\t|\tBacteria\t|\t\t|\tscientific name\t|',
            '2759\t|\tEukaryota\t|\t\t|\tscientific name\t|',
            '561\t|\tEscherichia\t|\t\t|\tscientific name\t|',
            '562\t|\tEscherichia coli\t|\t\t|\tscientific name\t|',
            '9605\t|\tHomo\t|\t\t|\tscientific name\t|',
            '9606\t|\tHomo sapiens\t|\t\t|\tscientific name\t|',
          ],
        );

        final controller = TaxonomyController(
          repository: repo,
          preferencesStore: prefsStore,
        );
        addTearDown(controller.dispose);
        await controller.init();

        // Persist filter and desktop navigation preferences via controller.
        controller.setHideNonSpecific(false);
        controller.setHideSubspecies(false);
        controller.setFilter(NameFilter.scientific);
        controller.setDesktopTreePaneWidth(440.0);
        controller.setTreeGrabPanEnabled(false);
        controller.setTreeAutoFollowHorizontal(false);
        await Future<void>.delayed(const Duration(milliseconds: 50));

        final persisted = await prefsStore.load();
        expect(persisted.hideNonSpecific, isFalse);
        expect(persisted.hideSubspecies, isFalse);
        expect(persisted.nameFilter, NameFilter.scientific);
        expect(persisted.desktopTreePaneWidth, 440.0);
        expect(persisted.treeGrabPanEnabled, isFalse);
        expect(persisted.treeAutoFollowHorizontal, isFalse);

        // Reveal both branches so we can test depth metrics & sibling collapse.
        controller.revealTaxon(562, clearSearch: false);
        controller.revealTaxon(9606, clearSearch: false);
        expect(controller.visibleTreeMaxDepth, 3);
        expect(controller.indexOfVisibleTaxon(9606), isNotNull);
        expect(controller.previousHistoryNode?.taxId, 562);
        expect(controller.nextHistoryNode, isNull);

        // Collapse siblings of Eukaryota (2759) collapses Bacteria (2) & its subtree.
        controller.collapseSiblingsOf(2759);
        expect(controller.expandedIds.contains(2), isFalse);
        expect(controller.expandedIds.contains(561), isFalse);
        expect(controller.expandedIds.contains(2759), isTrue);

        // Focus Clade (Subtree Hoisting) on Eukaryota (2759) resets depth to 0.
        controller.focusClade(2759);
        expect(controller.isCladeFocused, isTrue);
        expect(controller.focusRootTaxId, 2759);
        expect(controller.visibleTreeRows.first.$1.taxId, 2759);
        expect(controller.visibleTreeRows.first.$2, 0);
        expect(controller.visibleTreeMaxDepth, 2);
        expect(controller.focusRootLineage.map((n) => n.taxId), [1, 2759]);

        // collapseSubtree collapses Homo (9605) cleanly.
        controller.collapseSubtree(9605);
        expect(controller.expandedIds.contains(9605), isFalse);

        // collapseAll respects focused clade root.
        controller.collapseAll();
        expect(controller.expandedIds, {2759});
        expect(controller.visibleTreeRows.map((r) => r.$1.taxId), [2759, 9605]);

        // Revealing a taxon OUTSIDE the focused clade auto-resets focus to root.
        controller.revealTaxon(562, clearSearch: false);
        expect(controller.isCladeFocused, isFalse);
        expect(controller.focusRootTaxId, 1);
        expect(controller.indexOfVisibleTaxon(562), isNotNull);

        // Debounced selection recording does not spam history/recents during rapid stepping.
        controller.clearRecents();
        final beforeBack = controller.previousHistoryNode?.taxId;
        controller.selectTaxon(2, debounceRecord: true);
        controller.selectTaxon(561, debounceRecord: true);
        expect(controller.selectedTaxId, 561);
        expect(controller.recents, isEmpty);
        expect(controller.previousHistoryNode?.taxId, beforeBack);

        await Future<void>.delayed(const Duration(milliseconds: 520));
        expect(controller.recents.map((r) => r.taxId), [561]);
        expect(controller.previousHistoryNode?.taxId, 562);

        // History back/forward peek updates properly.
        controller.goBack();
        expect(controller.selectedTaxId, 562);
        expect(controller.nextHistoryNode?.taxId, 561);
      },
    );
  });

  group('Taxon formatting helpers', () {
    test('identifies italicized biological ranks and formats lineage & share text',
        () {
      expect(isItalicizedBiologicalRank('genus'), isTrue);
      expect(isItalicizedBiologicalRank('species'), isTrue);
      expect(isItalicizedBiologicalRank('subspecies'), isTrue);
      expect(isItalicizedBiologicalRank('varietas'), isTrue);
      expect(isItalicizedBiologicalRank('family'), isFalse);
      expect(isItalicizedBiologicalRank('no rank'), isFalse);

      const details = TaxonDetails(
        node: TaxonNode(
          taxId: 9606,
          parentTaxId: 9605,
          rank: 'species',
          scientificName: 'Homo sapiens',
          childCount: 0,
        ),
        names: [
          TaxonName(nameTxt: 'Homo sapiens', nameClass: 'scientific name'),
          TaxonName(nameTxt: 'human', nameClass: 'genbank common name'),
          TaxonName(nameTxt: 'man', nameClass: 'common name'),
        ],
        lineage: [
          TaxonNode(
            taxId: 1,
            parentTaxId: 1,
            rank: 'no rank',
            scientificName: 'root',
            childCount: 1,
          ),
          TaxonNode(
            taxId: 2759,
            parentTaxId: 1,
            rank: 'superkingdom',
            scientificName: 'Eukaryota',
            childCount: 1,
          ),
          TaxonNode(
            taxId: 9605,
            parentTaxId: 2759,
            rank: 'genus',
            scientificName: 'Homo',
            childCount: 1,
          ),
          TaxonNode(
            taxId: 9606,
            parentTaxId: 9605,
            rank: 'species',
            scientificName: 'Homo sapiens',
            childCount: 0,
          ),
        ],
        children: [],
      );

      expect(findPrimaryCommonName(details.names), 'human');
      expect(
        formatLineageText(details.lineage),
        'Eukaryota; Homo; Homo sapiens',
      );
      final share = buildShareTaxonText(details);
      expect(share, contains('Homo sapiens (human)'));
      expect(share, contains('NCBI TaxID: 9606'));
      expect(share, contains('Eukaryota; Homo; Homo sapiens'));
      expect(
        share,
        contains('https://www.ncbi.nlm.nih.gov/datasets/taxonomy/9606/'),
      );
    });
  });
}
