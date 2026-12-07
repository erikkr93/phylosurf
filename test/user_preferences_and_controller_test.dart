import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ncbi_taxonomy_explorer/data/models.dart';
import 'package:ncbi_taxonomy_explorer/data/ncbi_sync_service.dart';
import 'package:ncbi_taxonomy_explorer/data/taxonomy_database.dart';
import 'package:ncbi_taxonomy_explorer/services/user_preferences_store.dart';
import 'package:ncbi_taxonomy_explorer/state/search_worker.dart';
import 'package:ncbi_taxonomy_explorer/state/taxonomy_controller.dart';
import 'package:ncbi_taxonomy_explorer/utils/external_links.dart';
import 'package:path/path.dart' as p;

class _FakeNcbiSyncService extends NcbiSyncService {
  _FakeNcbiSyncService({required this.onBuild});

  Future<({int nodeCount, int nameCount})> Function({
    required String dbPath,
    required bool compactImport,
    required void Function(IngestProgress progress) onProgress,
    Future<void> Function()? onBeforeSwap,
  }) onBuild;

  UpdateCheckResult nextCheckResult = const UpdateCheckResult(
    updateAvailable: true,
    etag: '"v1"',
  );

  @override
  Future<UpdateCheckResult> checkForUpdate(DatabaseStatus current) async {
    return nextCheckResult;
  }

  @override
  Future<({int nodeCount, int nameCount})> downloadAndBuildDatabase({
    required String dbPath,
    required void Function(IngestProgress progress) onProgress,
    Future<void> Function()? onBeforeSwap,
    bool compactImport = false,
    String? etag,
    String? lastModified,
  }) {
    return onBuild(
      dbPath: dbPath,
      compactImport: compactImport,
      onProgress: onProgress,
      onBeforeSwap: onBeforeSwap,
    );
  }
}

class _ThrowingSearchWorker extends SearchWorker {
  bool running = true;
  int searchCalls = 0;

  @override
  bool get isRunning => running;

  @override
  Future<void> start(String dbPath) async {
    running = true;
  }

  @override
  Future<List<SearchResult>> search({
    required String query,
    required NameFilter filter,
    required bool hideNonSpecific,
    required bool hideSubspecies,
    int limit = 40,
  }) async {
    searchCalls++;
    throw StateError('Simulated worker isolate crash');
  }

  @override
  Future<void> close() async {
    running = false;
  }
}

class _GatedFileSearchWorker extends SearchWorker {
  final SearchWorker _delegate = SearchWorker();
  final Completer<void> searchStarted = Completer<void>();
  final Completer<void> releaseReply = Completer<void>();
  int searchCalls = 0;

  @override
  bool get isRunning => _delegate.isRunning;

  @override
  Future<void> start(String dbPath) => _delegate.start(dbPath);

  @override
  Future<List<SearchResult>> search({
    required String query,
    required NameFilter filter,
    required bool hideNonSpecific,
    required bool hideSubspecies,
    int limit = 40,
  }) async {
    searchCalls++;
    if (!searchStarted.isCompleted) {
      searchStarted.complete();
    }
    final results = await _delegate.search(
      query: query,
      filter: filter,
      hideNonSpecific: hideNonSpecific,
      hideSubspecies: hideSubspecies,
      limit: limit,
    );
    await releaseReply.future;
    return results;
  }

  @override
  Future<void> close() => _delegate.close();
}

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

    test(
        'P3-6 recovers from user_prefs.json.tmp when primary file is missing, empty, or corrupt',
        () async {
      final prefsFile = File(p.join(tempDir.path, 'user_prefs.json'));
      final tmpFile = File(p.join(tempDir.path, 'user_prefs.json.tmp'));

      const backupPrefs = UserPreferences(
        bookmarks: [
          SavedTaxon(
            taxId: 9606,
            scientificName: 'Homo sapiens',
            rank: 'species',
            commonName: 'human',
          ),
        ],
        preferredVoiceModelId: 'kitten-nano-en-v0_8-int8',
        hideSubspecies: false,
        desktopTreePaneWidth: 512.0,
      );
      await tmpFile.writeAsString(jsonEncode(backupPrefs.toJson()));

      final store = UserPreferencesStore(
        baseDirProvider: () async => tempDir,
      );

      // 1) Primary file missing -> falls back to .tmp.
      final fromMissing = await store.load();
      expect(fromMissing.bookmarks, backupPrefs.bookmarks);
      expect(fromMissing.preferredVoiceModelId, 'kitten-nano-en-v0_8-int8');
      expect(fromMissing.hideSubspecies, isFalse);
      expect(fromMissing.desktopTreePaneWidth, 512.0);

      // 2) Primary file empty -> falls back to .tmp.
      await prefsFile.writeAsString('   ');
      final fromEmpty = await store.load();
      expect(fromEmpty.bookmarks, backupPrefs.bookmarks);
      expect(fromEmpty.desktopTreePaneWidth, 512.0);

      // 3) Primary file corrupt JSON -> falls back to .tmp.
      await prefsFile.writeAsString('{truncated_json');
      final fromCorrupt = await store.load();
      expect(fromCorrupt.bookmarks, backupPrefs.bookmarks);
      expect(fromCorrupt.hideSubspecies, isFalse);
    });

    test('P3-6 coalesces 20 rapid save() calls and awaits completion via flush()',
        () async {
      var resolveCount = 0;
      final store = UserPreferencesStore(
        baseDirProvider: () async {
          resolveCount++;
          return tempDir;
        },
      );

      for (var i = 1; i <= 20; i++) {
        unawaited(
          store.save(
            UserPreferences(
              desktopTreePaneWidth: 300.0 + i,
              hideNonSpecific: i.isEven,
              nameFilter: i == 20 ? NameFilter.scientific : NameFilter.all,
            ),
          ),
        );
      }

      await store.flush();
      // At most 1 initial write + 1 coalesced latest snapshot write.
      expect(resolveCount, lessThanOrEqualTo(2));

      final reader = UserPreferencesStore(
        baseDirProvider: () async => tempDir,
      );
      final persisted = await reader.load();
      expect(persisted.desktopTreePaneWidth, 320.0);
      expect(persisted.hideNonSpecific, isTrue);
      expect(persisted.nameFilter, NameFilter.scientific);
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
        addTearDown(() async {
          controller.dispose();
          await controller.flushPendingPreferences();
          if (tempDir.existsSync()) {
            try {
              await tempDir.delete(recursive: true);
            } catch (_) {}
          }
        });
        await controller.init();

        // Persist filter and desktop navigation preferences via controller.
        controller.setHideNonSpecific(false);
        controller.setHideSubspecies(false);
        controller.setFilter(NameFilter.scientific);
        controller.setDesktopTreePaneWidth(440.0);
        controller.setTreeGrabPanEnabled(false);
        controller.setTreeAutoFollowHorizontal(false);
        await controller.flushPendingPreferences();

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
        await controller.flushPendingPreferences();
        expect(controller.recents.map((r) => r.taxId), [561]);
        expect(controller.previousHistoryNode?.taxId, 562);

        // History back/forward peek updates properly.
        controller.goBack();
        expect(controller.selectedTaxId, 562);
        expect(controller.nextHistoryNode?.taxId, 561);
      },
    );
  });

  group('Phase 1-5 Controller & Link Regression Tests', () {
    test(
        'P1-2 handles 0-byte and garbage taxonomy.db without leaking Windows locks, rebuilds via syncFromNcbi, and resets hasDatabase on failed swap',
        () async {
      final tempDir =
          await Directory.systemTemp.createTemp('phylosurf_p12_ctrl_');
      final worker1 = SearchWorker();
      final worker2 = SearchWorker();
      TaxonomyController? ctrl1;
      TaxonomyController? ctrl2;

      addTearDown(() async {
        ctrl1?.dispose();
        ctrl2?.dispose();
        await worker1.close();
        await worker2.close();
        await ctrl1?.flushPendingPreferences();
        await ctrl2?.flushPendingPreferences();
        if (tempDir.existsSync()) {
          await tempDir.delete(recursive: true);
        }
      });

      final dir1 = Directory(p.join(tempDir.path, 'empty_case'))..createSync();
      final dbPath1 = p.join(dir1.path, 'taxonomy.db');
      await File(dbPath1).writeAsBytes(const <int>[]);

      final syncService = _FakeNcbiSyncService(
        onBuild: ({
          required dbPath,
          required compactImport,
          required onProgress,
          onBeforeSwap,
        }) async {
          await onBeforeSwap?.call();
          if (File(dbPath).existsSync()) {
            // Proves no leaked Windows SQLite file lock exists on dbPath.
            File(dbPath).deleteSync();
          }
          final built = TaxonomyRepository.openFile(dbPath);
          final counts = TaxonomyRepository.populateFromLines(
            db: built.db,
            compactImport: compactImport,
            nodesLines: const [
              '1\t|\t1\t|\tno rank\t|\t\t|\t8\t|',
              '9606\t|\t1\t|\tspecies\t|\t\t|\t0\t|',
            ],
            namesLines: const [
              '1\t|\troot\t|\t\t|\tscientific name\t|',
              '9606\t|\tHomo sapiens\t|\t\t|\tscientific name\t|',
              '9606\t|\thuman\t|\t\t|\tgenbank common name\t|',
            ],
          );
          built.close();
          return counts;
        },
      );

      // 1) 0-byte taxonomy.db on init():
      ctrl1 = TaxonomyController(
        supportDirProvider: () async => dir1,
        syncService: syncService,
        searchWorker: worker1,
        keepScreenOnHandler: (_) async {},
      );
      await ctrl1.init();
      expect(ctrl1.hasDatabase, isFalse);
      expect(ctrl1.status?.exists, isFalse);
      expect(ctrl1.status?.dbPath, dbPath1);
      // Verify file is unlocked on Windows right after init().
      File(dbPath1).deleteSync();

      // 2) Garbage taxonomy.db on init() -> syncFromNcbi(force: true) rebuilds cleanly:
      final dir2 = Directory(p.join(tempDir.path, 'garbage_case'))..createSync();
      final dbPath2 = p.join(dir2.path, 'taxonomy.db');
      await File(dbPath2)
          .writeAsBytes(utf8.encode('corrupted-non-sqlite-payload!!'));

      ctrl2 = TaxonomyController(
        supportDirProvider: () async => dir2,
        syncService: syncService,
        searchWorker: worker2,
        keepScreenOnHandler: (_) async {},
      );
      await ctrl2.init();
      expect(ctrl2.hasDatabase, isFalse);
      expect(ctrl2.status?.exists, isFalse);
      expect(ctrl2.status?.dbPath, dbPath2);

      final rebuildResult = await ctrl2.syncFromNcbi(force: true);
      expect(rebuildResult.outcome, SyncOutcome.updated);
      expect(ctrl2.hasDatabase, isTrue);
      expect(ctrl2.status?.nodeCount, 2);
      expect(ctrl2.visibleTreeRows.map((r) => r.$1.taxId), [1, 9606]);

      // 3) Failed swap in syncFromNcbi (after onBeforeSwap closes _repo and dbPath is lost/corrupt):
      syncService.onBuild = ({
        required dbPath,
        required compactImport,
        required onProgress,
        onBeforeSwap,
      }) async {
        await onBeforeSwap?.call();
        await File(dbPath).writeAsBytes(utf8.encode('corrupt-after-failed-swap'));
        throw const FileSystemException('Simulated swap failure');
      };

      final failedResult = await ctrl2.syncFromNcbi(force: true);
      expect(failedResult.outcome, SyncOutcome.failed);
      expect(ctrl2.hasDatabase, isFalse);
      expect(ctrl2.status?.exists, isFalse);
      expect(ctrl2.status?.dbPath, dbPath2);
      expect(ctrl2.selectedTaxId, isNull);
      expect(ctrl2.selectedDetails, isNull);
      expect(ctrl2.expandedIds, isEmpty);
      expect(ctrl2.visibleTreeRows, isEmpty);
      // Corrupt leftover file must not be locked after failed reopen recovery.
      File(dbPath2).deleteSync();
    });

    test('P2-5 _runSearch falls back to repo.fuzzySearch when SearchWorker throws',
        () async {
      final repo = TaxonomyRepository.openInMemory();
      TaxonomyRepository.populateFromLines(
        db: repo.db,
        nodesLines: const [
          '1\t|\t1\t|\tno rank\t|\t\t|\t8\t|',
          '9606\t|\t1\t|\tspecies\t|\t\t|\t0\t|',
        ],
        namesLines: const [
          '1\t|\troot\t|\t\t|\tscientific name\t|',
          '9606\t|\tHomo sapiens\t|\t\t|\tscientific name\t|',
          '9606\t|\thuman\t|\t\t|\tgenbank common name\t|',
        ],
      );

      final throwingWorker = _ThrowingSearchWorker();
      final controller = TaxonomyController(
        repository: repo,
        searchWorker: throwingWorker,
      );
      addTearDown(controller.dispose);
      await controller.init();

      controller.setQuery('Homo');
      await Future<void>.delayed(const Duration(milliseconds: 220));

      expect(throwingWorker.searchCalls, 1);
      expect(controller.isSearching, isFalse);
      expect(controller.searchResults, isNotEmpty);
      expect(controller.searchResults.first.taxId, 9606);
    });

    test(
        'P3-1 revealTaxon bridges unclassified/non-specific and species ancestors with working collapse chevrons',
        () async {
      final repo = TaxonomyRepository.openInMemory();
      TaxonomyRepository.populateFromLines(
        db: repo.db,
        nodesLines: const [
          '1\t|\t1\t|\tno rank\t|\t\t|\t8\t|',
          '20\t|\t1\t|\tno rank\t|\t\t|\t0\t|',
          '21\t|\t20\t|\tspecies\t|\t\t|\t0\t|',
          '22\t|\t21\t|\tsubspecies\t|\t\t|\t0\t|',
        ],
        namesLines: const [
          '1\t|\troot\t|\t\t|\tscientific name\t|',
          '20\t|\tunclassified Bacteria\t|\t\t|\tscientific name\t|',
          '21\t|\tEscherichia coli\t|\t\t|\tscientific name\t|',
          '22\t|\tEscherichia coli K-12\t|\t\t|\tscientific name\t|',
        ],
      );

      final controller = TaxonomyController(repository: repo);
      addTearDown(controller.dispose);
      await controller.init();

      expect(controller.hideNonSpecific, isTrue);
      expect(controller.hideSubspecies, isTrue);
      expect(controller.visibleTreeRows.map((r) => r.$1.taxId), [1]);

      controller.revealTaxon(21);
      expect(controller.visibleTreeRows.map((r) => r.$1.taxId), [1, 20, 21]);
      final node20 = controller.nodeCache[20]!;
      expect(controller.canExpandNode(node20), isTrue);

      // Also bridges species when revealing a subspecies while hideSubspecies is true.
      controller.revealTaxon(22);
      expect(
        controller.visibleTreeRows.map((r) => r.$1.taxId),
        [1, 20, 21, 22],
      );
      final node21 = controller.nodeCache[21]!;
      expect(controller.canExpandNode(node21), isTrue);
    });

    test(
        'P3-2 revealTaxon(clearSearch: true) cancels debounce and ignores in-flight file-backed SearchWorker reply',
        () async {
      final tempDir =
          await Directory.systemTemp.createTemp('phylosurf_p32_search_');
      final dbPath = p.join(tempDir.path, 'taxonomy.db');
      final seeded = TaxonomyRepository.openFile(dbPath);
      TaxonomyRepository.populateFromLines(
        db: seeded.db,
        nodesLines: const [
          '1\t|\t1\t|\tno rank\t|\t\t|\t8\t|',
          '562\t|\t1\t|\tspecies\t|\t\t|\t0\t|',
          '9606\t|\t1\t|\tspecies\t|\t\t|\t0\t|',
        ],
        namesLines: const [
          '1\t|\troot\t|\t\t|\tscientific name\t|',
          '562\t|\tEscherichia coli\t|\t\t|\tscientific name\t|',
          '9606\t|\tHomo sapiens\t|\t\t|\tscientific name\t|',
        ],
      );
      seeded.close();

      final gatedWorker = _GatedFileSearchWorker();
      final controller = TaxonomyController(
        supportDirProvider: () async => tempDir,
        searchWorker: gatedWorker,
        keepScreenOnHandler: (_) async {},
      );
      addTearDown(() async {
        if (!gatedWorker.releaseReply.isCompleted) {
          gatedWorker.releaseReply.complete();
        }
        controller.dispose();
        await gatedWorker.close();
        await controller.flushPendingPreferences();
        if (tempDir.existsSync()) {
          await tempDir.delete(recursive: true);
        }
      });

      await controller.init();
      expect(gatedWorker.isRunning, isTrue);

      // Start search and wait until the file-backed worker search is actively in-flight.
      controller.setQuery('Escherichia');
      await gatedWorker.searchStarted.future;
      expect(controller.isSearching, isTrue);

      // Clear search via revealTaxon while worker reply is still pending.
      controller.revealTaxon(9606, clearSearch: true);
      expect(controller.query, isEmpty);
      expect(controller.isSearching, isFalse);
      expect(controller.searchResults, isEmpty);
      expect(controller.selectedTaxId, 9606);

      // Allow the stale worker response to arrive; it must be ignored.
      gatedWorker.releaseReply.complete();
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(controller.isSearching, isFalse);
      expect(controller.searchResults, isEmpty);

      // Also verify pending debounce timer is cancelled before reaching the worker.
      final callsBefore = gatedWorker.searchCalls;
      controller.setQuery('Homo');
      expect(controller.isSearching, isTrue);
      controller.revealTaxon(562, clearSearch: true);
      await Future<void>.delayed(const Duration(milliseconds: 220));
      expect(gatedWorker.searchCalls, callsBefore);
      expect(controller.isSearching, isFalse);
      expect(controller.searchResults, isEmpty);
    });

    test(
        'P3-3 selectTaxon and revealTaxon ignore nonexistent TaxIDs and cache history peek nodes',
        () async {
      final repo = TaxonomyRepository.openInMemory();
      TaxonomyRepository.populateFromLines(
        db: repo.db,
        nodesLines: const [
          '1\t|\t1\t|\tno rank\t|\t\t|\t8\t|',
          '2759\t|\t1\t|\tsuperkingdom\t|\t\t|\t0\t|',
          '9605\t|\t2759\t|\tgenus\t|\t\t|\t0\t|',
          '9606\t|\t9605\t|\tspecies\t|\t\t|\t0\t|',
        ],
        namesLines: const [
          '1\t|\troot\t|\t\t|\tscientific name\t|',
          '2759\t|\tEukaryota\t|\t\t|\tscientific name\t|',
          '9605\t|\tHomo\t|\t\t|\tscientific name\t|',
          '9606\t|\tHomo sapiens\t|\t\t|\tscientific name\t|',
        ],
      );

      final controller = TaxonomyController(repository: repo);
      addTearDown(controller.dispose);
      await controller.init();

      // From initial state (canGoBack == false):
      controller.selectTaxon(999999);
      controller.revealTaxon(999999, clearSearch: false);
      expect(controller.selectedTaxId, 1);
      expect(controller.canGoBack, isFalse);

      // Focus clade Eukaryota (2759) and test nonexistent TaxID preservation:
      controller.focusClade(2759);
      final detailsBefore = controller.selectedDetails;
      expect(controller.focusRootTaxId, 2759);
      expect(controller.selectedTaxId, 2759);
      expect(controller.canGoBack, isTrue);

      controller.selectTaxon(999999);
      controller.revealTaxon(999999);

      expect(controller.focusRootTaxId, 2759);
      expect(controller.selectedTaxId, 2759);
      expect(controller.selectedDetails, same(detailsBefore));
      expect(controller.canGoBack, isTrue);

      // Verify previousHistoryNode & nextHistoryNode cache loaded nodes into nodeCache.
      controller.nodeCache.remove(1);
      expect(controller.nodeCache.containsKey(1), isFalse);
      expect(controller.previousHistoryNode?.taxId, 1);
      expect(controller.nodeCache.containsKey(1), isTrue);

      controller.goBack();
      controller.nodeCache.remove(2759);
      expect(controller.nextHistoryNode?.taxId, 2759);
      expect(controller.nodeCache.containsKey(2759), isTrue);
    });

    test(
        'P3-4 prevents 0-child filtered expansions/hoists, un-strands focusRootTaxId on filter toggle, and avoids unexpanded ancestors in collapseSiblingsOf',
        () async {
      final repo = TaxonomyRepository.openInMemory();
      TaxonomyRepository.populateFromLines(
        db: repo.db,
        nodesLines: const [
          '1\t|\t1\t|\tno rank\t|\t\t|\t8\t|',
          '50\t|\t1\t|\tgenus\t|\t\t|\t0\t|',
          '51\t|\t50\t|\tspecies\t|\t\t|\t0\t|',
          '2759\t|\t1\t|\tsuperkingdom\t|\t\t|\t0\t|',
          '9605\t|\t2759\t|\tgenus\t|\t\t|\t0\t|',
          '9606\t|\t9605\t|\tspecies\t|\t\t|\t0\t|',
          '63221\t|\t9606\t|\tsubspecies\t|\t\t|\t0\t|',
        ],
        namesLines: const [
          '1\t|\troot\t|\t\t|\tscientific name\t|',
          '50\t|\tFilteredGenus\t|\t\t|\tscientific name\t|',
          '51\t|\tFilteredGenus sp. 1\t|\t\t|\tscientific name\t|',
          '2759\t|\tEukaryota\t|\t\t|\tscientific name\t|',
          '9605\t|\tHomo\t|\t\t|\tscientific name\t|',
          '9606\t|\tHomo sapiens\t|\t\t|\tscientific name\t|',
          '63221\t|\tHomo sapiens neanderthalensis\t|\t\t|\tscientific name\t|',
        ],
      );

      final controller = TaxonomyController(repository: repo);
      addTearDown(controller.dispose);
      await controller.init();

      // 1) 0-child filtered taxon: toggleExpanded & focusClade are no-ops and hide dead chevron.
      final node50 = controller.nodeCache[50]!;
      expect(node50.childCount, 1);
      expect(controller.canExpandNode(node50), isTrue);

      controller.toggleExpanded(50);
      expect(controller.expandedIds.contains(50), isFalse);
      expect(controller.canExpandNode(node50), isFalse);

      controller.childrenCache.remove(50);
      expect(controller.canExpandNode(node50), isTrue);
      controller.focusClade(50);
      expect(controller.focusRootTaxId, 1);
      expect(controller.expandedIds.contains(50), isFalse);
      expect(controller.canExpandNode(node50), isFalse);

      // 2) _refreshActiveFilters un-strands focusRootTaxId when hideSubspecies turns on.
      controller.setHideSubspecies(false);
      controller.focusClade(9606);
      expect(controller.focusRootTaxId, 9606);
      expect(
        controller.visibleTreeRows.map((r) => r.$1.taxId),
        [9606, 63221],
      );

      controller.setHideSubspecies(true);
      expect(controller.focusRootTaxId, 9605);
      expect(
        controller.focusRootLineage.map((n) => n.taxId),
        [1, 2759, 9605],
      );
      expect(controller.expandedIds.contains(9606), isFalse);
      expect(controller.expandedIds.contains(9605), isTrue);
      expect(controller.visibleTreeRows.map((r) => r.$1.taxId), [9605, 9606]);

      // 3) collapseSiblingsOf does not add unexpanded ancestors above _focusRootTaxId.
      controller.focusClade(2759);
      controller.collapseAll();
      expect(controller.expandedIds, {2759});

      controller.toggleExpanded(9605);
      expect(controller.expandedIds, {2759, 9605});

      controller.collapseSiblingsOf(9605);
      expect(controller.expandedIds.contains(1), isFalse);
      expect(controller.expandedIds, {2759, 9605});
    });

    test(
        'P3-5 openExternalUri returns false when launcher throws PlatformException or MissingPluginException',
        () async {
      final uri = buildNcbiTaxonomyUri(9606);

      final fromPlatformError = await openExternalUri(
        uri,
        launcher: (_) async {
          throw PlatformException(
            code: 'ACTIVITY_NOT_FOUND',
            message: 'No browser available',
          );
        },
      );
      expect(fromPlatformError, isFalse);

      final fromMissingPlugin = await openExternalUri(
        uri,
        launcher: (_) async {
          throw MissingPluginException('No implementation found for launch');
        },
      );
      expect(fromMissingPlugin, isFalse);

      final fromSuccess = await openExternalUri(
        uri,
        launcher: (_) async => true,
      );
      expect(fromSuccess, isTrue);
    });

    test('P3-6 collapseAll prunes collapsed branches from childrenCache and nodeCache',
        () async {
      final nodesLines = <String>[
        '1\t|\t1\t|\tno rank\t|\t\t|\t8\t|',
        '2\t|\t1\t|\tsuperkingdom\t|\t\t|\t0\t|',
        '2759\t|\t1\t|\tsuperkingdom\t|\t\t|\t0\t|',
        '9605\t|\t2759\t|\tgenus\t|\t\t|\t0\t|',
        '9606\t|\t9605\t|\tspecies\t|\t\t|\t0\t|',
      ];
      final namesLines = <String>[
        '1\t|\troot\t|\t\t|\tscientific name\t|',
        '2\t|\tBacteria\t|\t\t|\tscientific name\t|',
        '2759\t|\tEukaryota\t|\t\t|\tscientific name\t|',
        '9605\t|\tHomo\t|\t\t|\tscientific name\t|',
        '9606\t|\tHomo sapiens\t|\t\t|\tscientific name\t|',
      ];
      for (var id = 100; id < 120; id++) {
        nodesLines.add('$id\t|\t2\t|\tspecies\t|\t\t|\t0\t|');
        namesLines.add('$id\t|\tBacterium_$id\t|\t\t|\tscientific name\t|');
      }

      final repo = TaxonomyRepository.openInMemory();
      TaxonomyRepository.populateFromLines(
        db: repo.db,
        nodesLines: nodesLines,
        namesLines: namesLines,
      );

      final controller = TaxonomyController(repository: repo);
      addTearDown(controller.dispose);
      await controller.init();

      controller.toggleExpanded(2);
      controller.toggleExpanded(2759);
      controller.toggleExpanded(9605);
      expect(controller.childrenCache.keys, containsAll([1, 2, 2759, 9605]));
      expect(controller.nodeCache.containsKey(100), isTrue);
      expect(controller.nodeCache.containsKey(9606), isTrue);

      controller.collapseAll();
      expect(controller.childrenCache.keys.toSet(), {1});
      expect(controller.nodeCache.containsKey(100), isFalse);
      expect(controller.nodeCache.containsKey(9606), isFalse);
      expect(controller.nodeCache.keys, containsAll([1, 2, 2759]));
    });

    test(
        'P5-7 toggleBookmark on an unselected taxon populates commonName from repo.getPrimaryCommonName',
        () async {
      final repo = TaxonomyRepository.openInMemory();
      TaxonomyRepository.populateFromLines(
        db: repo.db,
        nodesLines: const [
          '1\t|\t1\t|\tno rank\t|\t\t|\t8\t|',
          '561\t|\t1\t|\tgenus\t|\t\t|\t0\t|',
          '562\t|\t561\t|\tspecies\t|\t\t|\t0\t|',
          '9606\t|\t1\t|\tspecies\t|\t\t|\t0\t|',
        ],
        namesLines: const [
          '1\t|\troot\t|\t\t|\tscientific name\t|',
          '561\t|\tEscherichia\t|\t\t|\tscientific name\t|',
          '562\t|\tEscherichia coli\t|\t\t|\tscientific name\t|',
          '562\t|\tE. coli\t|\t\t|\tcommon name\t|',
          '9606\t|\tHomo sapiens\t|\t\t|\tscientific name\t|',
          '9606\t|\tman\t|\t\t|\tcommon name\t|',
          '9606\t|\thuman\t|\t\t|\tgenbank common name\t|',
        ],
      );

      final controller = TaxonomyController(repository: repo);
      addTearDown(controller.dispose);
      await controller.init();

      // Root (1) is currently selected, so 9606, 562, and 561 are all unselected.
      expect(controller.selectedTaxId, 1);

      controller.toggleBookmark(repo.getNode(9606)!);
      expect(controller.bookmarks.first.taxId, 9606);
      expect(controller.bookmarks.first.commonName, 'human');

      controller.toggleBookmark(repo.getNode(562)!);
      expect(controller.bookmarks.first.taxId, 562);
      expect(controller.bookmarks.first.commonName, 'E. coli');

      controller.toggleBookmark(repo.getNode(561)!);
      expect(controller.bookmarks.first.taxId, 561);
      expect(controller.bookmarks.first.commonName, isNull);
    });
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
