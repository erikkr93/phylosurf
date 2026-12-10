import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../data/models.dart';
import '../data/ncbi_sync_service.dart';
import '../data/taxon_filter.dart';
import '../data/taxonomy_database.dart';
import '../scanner/ocr_models.dart';
import '../services/android_platform_bridge.dart';
import '../services/macos_platform_bridge.dart';
import '../services/user_preferences_store.dart';
import '../utils/external_links.dart';
import 'search_worker.dart';

class TaxonomyController extends ChangeNotifier {
  TaxonomyController({
    TaxonomyRepository? repository,
    NcbiSyncService? syncService,
    UserPreferencesStore? preferencesStore,
    Future<void> Function(bool enabled)? keepScreenOnHandler,
    Future<Directory> Function()? supportDirProvider,
    SearchWorker? searchWorker,
  })  : _repo = repository,
        _syncService = syncService ?? NcbiSyncService(),
        _preferencesStore = preferencesStore ??
            UserPreferencesStore(
              baseDirProvider: supportDirProvider,
              inMemory: repository != null,
            ),
        _keepScreenOnHandler = keepScreenOnHandler ?? _defaultKeepAwake,
        _supportDirProvider =
            supportDirProvider ?? getApplicationSupportDirectory,
        _searchWorker = searchWorker ?? SearchWorker();

  static Future<void> _defaultKeepAwake(bool enabled) async {
    await AndroidPlatformBridge.setKeepScreenOn(enabled);
    await MacosPlatformBridge.setPreventSleep(enabled);
  }

  static const int _maxRecents = 12;
  static const int _maxNodeCacheEntries = 50000;
  static const int _maxChildrenCacheEntries = 512;

  TaxonomyRepository? _repo;
  final NcbiSyncService _syncService;
  final UserPreferencesStore _preferencesStore;
  final Future<void> Function(bool enabled) _keepScreenOnHandler;
  final Future<Directory> Function() _supportDirProvider;
  final SearchWorker _searchWorker;

  DatabaseStatus? _status;
  bool _isInitializing = true;
  bool _isSyncing = false;
  bool _isSearching = false;
  bool _isDisposed = false;
  int _searchSeq = 0;
  IngestProgress? _syncProgress;
  String? _syncError;

  String _query = '';
  NameFilter _filter = NameFilter.all;
  bool _hideNonSpecific = true;
  bool _hideSubspecies = true;
  List<SearchResult> _searchResults = const [];
  Timer? _searchDebounce;
  Timer? _selectionRecordTimer;

  final Map<int, TaxonNode> _nodeCache = {};
  final Map<int, List<TaxonNode>> _childrenCache = {};
  final Set<int> _expandedIds = {};
  List<(TaxonNode, int)>? _cachedVisibleRows;
  int _cachedMaxDepth = 0;
  Map<int, int>? _cachedVisibleIndexByTaxId;
  int _focusRootTaxId = 1;
  List<TaxonNode> _focusRootLineage = const [];
  final List<int> _history = [];
  int _historyIndex = -1;
  int? _selectedTaxId;
  TaxonDetails? _selectedDetails;

  final List<SavedTaxon> _bookmarks = [];
  final List<SavedTaxon> _recents = [];
  String? _preferredVoiceModelId;
  double? _desktopTreePaneWidth;
  bool _treeGrabPanEnabled = true;
  bool _treeAutoFollowHorizontal = true;

  DatabaseStatus? get status => _status;
  bool get isInitializing => _isInitializing;
  bool get isSyncing => _isSyncing;
  bool get isSearching => _isSearching;
  IngestProgress? get syncProgress => _syncProgress;
  String? get syncError => _syncError;
  bool get hasDatabase => (_status?.exists ?? false) && (_status?.nodeCount ?? 0) > 0;
  bool get isCompactDatabase => _status?.compactImport ?? false;

  String get query => _query;
  NameFilter get filter => _filter;
  bool get hideNonSpecific => _hideNonSpecific;
  bool get hideSubspecies => _hideSubspecies;
  List<SearchResult> get searchResults => _searchResults;

  List<SavedTaxon> get bookmarks => List<SavedTaxon>.unmodifiable(_bookmarks);
  List<SavedTaxon> get recents => List<SavedTaxon>.unmodifiable(_recents);
  String? get preferredVoiceModelId => _preferredVoiceModelId;
  double? get desktopTreePaneWidth => _desktopTreePaneWidth;
  bool get treeGrabPanEnabled => _treeGrabPanEnabled;
  bool get treeAutoFollowHorizontal => _treeAutoFollowHorizontal;
  int get focusRootTaxId => _focusRootTaxId;
  bool get isCladeFocused => _focusRootTaxId != 1;
  List<TaxonNode> get focusRootLineage => _focusRootLineage;

  bool isBookmarked(int taxId) => _bookmarks.any((b) => b.taxId == taxId);

  List<(TaxonNode, int)> get visibleTreeRows {
    if (_cachedVisibleRows == null) {
      _rebuildVisibleTreeCache();
    }
    return _cachedVisibleRows!;
  }

  int get visibleTreeMaxDepth {
    if (_cachedVisibleRows == null) {
      _rebuildVisibleTreeCache();
    }
    return _cachedMaxDepth;
  }

  Map<int, int> get visibleRowIndexByTaxId {
    if (_cachedVisibleIndexByTaxId == null) {
      _rebuildVisibleTreeCache();
    }
    return _cachedVisibleIndexByTaxId!;
  }

  int? indexOfVisibleTaxon(int taxId) => visibleRowIndexByTaxId[taxId];

  void _invalidateVisibleRows() {
    _cachedVisibleRows = null;
    _cachedMaxDepth = 0;
    _cachedVisibleIndexByTaxId = null;
  }

  void _rebuildVisibleTreeCache() {
    final out = <(TaxonNode, int)>[];
    final indexByTaxId = <int, int>{};
    var maxDepth = 0;

    void collect(int taxId, int depth) {
      if (depth > 128) return;
      final node = _nodeCache[taxId];
      if (node == null) return;
      final rowIndex = out.length;
      out.add((node, depth));
      indexByTaxId[taxId] = rowIndex;
      if (depth > maxDepth) {
        maxDepth = depth;
      }
      if (_expandedIds.contains(taxId)) {
        final children = _childrenCache[taxId];
        if (children != null) {
          for (final child in children) {
            collect(child.taxId, depth + 1);
          }
        }
      }
    }

    collect(_focusRootTaxId, 0);
    _cachedVisibleRows = List<(TaxonNode, int)>.unmodifiable(out);
    _cachedMaxDepth = maxDepth;
    _cachedVisibleIndexByTaxId = Map<int, int>.unmodifiable(indexByTaxId);
  }

  bool canExpandNode(TaxonNode taxon) {
    if (_expandedIds.contains(taxon.taxId) &&
        (_childrenCache[taxon.taxId]?.isNotEmpty ?? false)) {
      return true;
    }
    if (_childrenCache.containsKey(taxon.taxId) &&
        _childrenCache[taxon.taxId]!.isEmpty) {
      return false;
    }
    if (taxon.childCount <= 0) return false;
    if (_hideSubspecies) {
      final rank = taxon.rank.trim().toLowerCase();
      if (rank == 'species' || isInfraspecificRank(rank)) return false;
    }
    return true;
  }

  TaxonNode? _getOrLoadNode(int taxId) {
    final cached = _nodeCache[taxId];
    if (cached != null) return cached;
    final loaded = _repo?.getNode(taxId);
    if (loaded != null) {
      _nodeCache[taxId] = loaded;
    }
    return loaded;
  }

  List<TaxonNode> _getOrLoadChildren(int taxId) {
    final cached = _childrenCache[taxId];
    if (cached != null) return cached;
    final repo = _repo;
    if (repo == null) return const [];
    final children = repo.getChildren(
      taxId,
      hideNonSpecific: _hideNonSpecific,
      hideSubspecies: _hideSubspecies,
    );
    final stored = children.isEmpty ? const <TaxonNode>[] : children;
    _childrenCache[taxId] = stored;
    for (final c in stored) {
      _nodeCache[c.taxId] = c;
    }
    return stored;
  }

  void _pruneCachesIfNeeded() {
    if (_nodeCache.length > _maxNodeCacheEntries ||
        _childrenCache.length > _maxChildrenCacheEntries) {
      _pruneCaches();
    }
  }

  void _pruneCaches({bool forceNodePrune = false}) {
    _childrenCache.removeWhere(
      (taxId, _) => !_expandedIds.contains(taxId) && taxId != _focusRootTaxId,
    );
    if (!forceNodePrune && _nodeCache.length <= _maxNodeCacheEntries) {
      return;
    }
    final keepIds = <int>{
      1,
      _focusRootTaxId,
      ..._expandedIds,
      ..._history,
    };
    for (final children in _childrenCache.values) {
      for (final child in children) {
        keepIds.add(child.taxId);
      }
    }
    for (final node in _focusRootLineage) {
      keepIds.add(node.taxId);
    }
    final selectedId = _selectedTaxId;
    if (selectedId != null) {
      keepIds.add(selectedId);
    }
    final details = _selectedDetails;
    if (details != null) {
      keepIds.add(details.node.taxId);
      for (final node in details.lineage) {
        keepIds.add(node.taxId);
      }
      for (final child in details.children) {
        keepIds.add(child.taxId);
      }
    }
    _nodeCache.removeWhere((taxId, _) => !keepIds.contains(taxId));
  }

  void _resetDatabaseState() {
    _selectionRecordTimer?.cancel();
    _searchDebounce?.cancel();
    _nodeCache.clear();
    _childrenCache.clear();
    _expandedIds.clear();
    _focusRootTaxId = 1;
    _focusRootLineage = const [];
    _history.clear();
    _historyIndex = -1;
    _selectedTaxId = null;
    _selectedDetails = null;
    _searchResults = const [];
    _isSearching = false;
    _searchSeq++;
    _invalidateVisibleRows();
  }

  Map<int, TaxonNode> get nodeCache => _nodeCache;
  Map<int, List<TaxonNode>> get childrenCache => _childrenCache;
  Set<int> get expandedIds => _expandedIds;
  bool get canGoBack => _historyIndex > 0;
  bool get canGoForward =>
      _historyIndex >= 0 && _historyIndex < _history.length - 1;
  TaxonNode? get previousHistoryNode =>
      canGoBack ? _getOrLoadNode(_history[_historyIndex - 1]) : null;
  TaxonNode? get nextHistoryNode =>
      canGoForward ? _getOrLoadNode(_history[_historyIndex + 1]) : null;
  int? get selectedTaxId => _selectedTaxId;
  TaxonDetails? get selectedDetails => _selectedDetails;
  TaxonomyRepository? get repository => _repo;

  /// Resolves the canonical rank order for [taxId], falling back to the
  /// nearest ranked ancestor when [taxId] is unranked (`clade` / `no rank`).
  int resolveEffectiveRankOrder(int taxId) {
    final repo = _repo;
    if (repo != null) {
      final lineage = repo.getLineage(taxId);
      for (var i = lineage.length - 1; i >= 0; i--) {
        final order = taxonomicRankOrder(lineage[i].rank);
        if (order != null) return order;
      }
      return 0;
    }
    final cached = _nodeCache[taxId];
    if (cached != null) {
      return taxonomicRankOrder(cached.rank) ?? 0;
    }
    return 0;
  }

  Future<void> flushPendingPreferences() => _preferencesStore.flush();

  Future<void> init() async {
    _isInitializing = true;
    notifyListeners();

    try {
      final prefs = await _preferencesStore.load();
      if (_isDisposed) return;
      _bookmarks
        ..clear()
        ..addAll(prefs.bookmarks);
      _recents
        ..clear()
        ..addAll(prefs.recents.where((r) => r.taxId != 1).take(_maxRecents));
      _preferredVoiceModelId = prefs.preferredVoiceModelId;
      _hideNonSpecific = prefs.hideNonSpecific;
      _hideSubspecies = prefs.hideSubspecies;
      _filter = prefs.nameFilter;
      _desktopTreePaneWidth = prefs.desktopTreePaneWidth;
      _treeGrabPanEnabled = prefs.treeGrabPanEnabled;
      _treeAutoFollowHorizontal = prefs.treeAutoFollowHorizontal;

      if (_repo != null) {
        _status = _repo!.getStatus();
        _loadInitialTree();
        return;
      }

      final dir = await _supportDirProvider();
      if (_isDisposed) return;
      final resolvedDbPath = p.join(dir.path, 'taxonomy.db');
      if (File(resolvedDbPath).existsSync()) {
        try {
          final opened = TaxonomyRepository.openFile(resolvedDbPath);
          _repo = opened;
          final status = opened.getStatus();
          _status = status;
          if (!status.exists || status.nodeCount == 0) {
            await _searchWorker.close();
            final r = _repo;
            _repo = null;
            r?.close();
            _resetDatabaseState();
            _status = DatabaseStatus(
              exists: false,
              dbPath: resolvedDbPath,
              dbSizeBytes: status.dbSizeBytes ?? 0,
            );
            if (_isDisposed) return;
          } else {
            _loadInitialTree();
            await _searchWorker.start(resolvedDbPath);
            if (_isDisposed) {
              await _searchWorker.close();
              final r = _repo;
              _repo = null;
              r?.close();
              return;
            }
          }
        } catch (e) {
          final prevSize = _status?.dbSizeBytes ?? 0;
          await _searchWorker.close();
          final r = _repo;
          _repo = null;
          try {
            r?.close();
          } catch (_) {}
          _resetDatabaseState();
          _status = DatabaseStatus(
            exists: false,
            dbPath: resolvedDbPath,
            dbSizeBytes: prevSize,
          );
          _syncError = 'Failed to open local database: $e';
          if (_isDisposed) return;
        }
      } else {
        _status = DatabaseStatus(exists: false, dbPath: resolvedDbPath);
      }
    } catch (e) {
      _syncError = 'Failed to open local database: $e';
    } finally {
      _isInitializing = false;
      if (!_isDisposed) {
        notifyListeners();
      }
    }
  }

  void _loadInitialTree() {
    final repo = _repo;
    if (repo == null) return;

    _selectionRecordTimer?.cancel();
    _nodeCache.clear();
    _childrenCache.clear();
    _expandedIds.clear();
    _focusRootTaxId = 1;
    _focusRootLineage = const [];
    _invalidateVisibleRows();

    final root = repo.getNode(1);
    if (root == null) return;

    _nodeCache[1] = root;
    final rootChildren = _getOrLoadChildren(1);
    if (rootChildren.isNotEmpty) {
      _expandedIds.add(1);
    }

    _selectedTaxId = 1;
    _selectedDetails = repo.getTaxonDetails(
      1,
      hideNonSpecific: _hideNonSpecific,
      hideSubspecies: _hideSubspecies,
    );
    _history
      ..clear()
      ..add(1);
    _historyIndex = 0;
  }

  void setQuery(String value) {
    _query = value;
    _searchDebounce?.cancel();
    if (value.trim().isEmpty) {
      _searchSeq++;
      _isSearching = false;
      _searchResults = const [];
      notifyListeners();
      return;
    }
    _isSearching = true;
    notifyListeners();
    _searchDebounce = Timer(const Duration(milliseconds: 180), _runSearch);
  }

  void setFilter(NameFilter value) {
    if (_filter == value) return;
    _filter = value;
    _persistPreferences();
    if (_query.trim().isNotEmpty) {
      unawaited(_runSearch());
    } else {
      notifyListeners();
    }
  }

  void setHideNonSpecific(bool value) {
    if (_hideNonSpecific == value) return;
    _hideNonSpecific = value;
    _persistPreferences();
    _refreshActiveFilters();
  }

  void setHideSubspecies(bool value) {
    if (_hideSubspecies == value) return;
    _hideSubspecies = value;
    _persistPreferences();
    _refreshActiveFilters();
  }

  void _refreshActiveFilters() {
    final repo = _repo;
    if (repo != null) {
      _childrenCache.clear();
      final previouslyExpanded = _expandedIds.toList();
      for (final expandedId in previouslyExpanded) {
        final children = _getOrLoadChildren(expandedId);
        if (children.isEmpty) {
          _expandedIds.remove(expandedId);
        }
      }

      if (_focusRootTaxId != 1) {
        final focusChildren = _getOrLoadChildren(_focusRootTaxId);
        if (focusChildren.isEmpty) {
          final lineage = _focusRootLineage.isNotEmpty
              ? _focusRootLineage
              : repo.getLineage(_focusRootTaxId);
          var newFocusId = 1;
          var newFocusIndex = -1;
          for (int i = lineage.length - 1; i >= 0; i--) {
            final candidate = lineage[i];
            if (candidate.taxId == _focusRootTaxId) continue;
            _nodeCache[candidate.taxId] = candidate;
            final candidateChildren = _getOrLoadChildren(candidate.taxId);
            if (candidateChildren.isNotEmpty) {
              newFocusId = candidate.taxId;
              newFocusIndex = i;
              break;
            }
          }

          if (newFocusId == 1) {
            _focusRootTaxId = 1;
            _focusRootLineage = const [];
            final root = _nodeCache[1] ?? repo.getNode(1);
            if (root != null) {
              _nodeCache[1] = root;
            }
            final rootChildren = _getOrLoadChildren(1);
            if (rootChildren.isNotEmpty) {
              _expandedIds.add(1);
            } else {
              _expandedIds.remove(1);
            }
          } else {
            _focusRootTaxId = newFocusId;
            _focusRootLineage = List<TaxonNode>.unmodifiable(
              lineage.sublist(0, newFocusIndex + 1),
            );
            _expandedIds.add(newFocusId);
            _getOrLoadChildren(newFocusId);
          }
        }
      }

      if (_selectedTaxId != null) {
        _selectedDetails = repo.getTaxonDetails(
          _selectedTaxId!,
          hideNonSpecific: _hideNonSpecific,
          hideSubspecies: _hideSubspecies,
        );
      }
      _invalidateVisibleRows();
      _pruneCaches(forceNodePrune: true);
      if (_query.trim().isNotEmpty) {
        unawaited(_runSearch());
        return;
      }
    }
    notifyListeners();
  }

  Future<void> _runSearch() async {
    _searchDebounce?.cancel();
    final repo = _repo;
    final q = _query.trim();
    final seq = ++_searchSeq;
    if (repo == null || q.isEmpty) {
      _isSearching = false;
      _searchResults = const [];
      if (!_isDisposed) {
        notifyListeners();
      }
      return;
    }

    if (_searchWorker.isRunning) {
      _isSearching = true;
      if (!_isDisposed) {
        notifyListeners();
      }
      try {
        final results = await _searchWorker.search(
          query: q,
          filter: _filter,
          hideNonSpecific: _hideNonSpecific,
          hideSubspecies: _hideSubspecies,
          limit: 40,
        );
        if (_isDisposed || seq != _searchSeq) return;
        _searchResults = results;
      } catch (_) {
        if (_isDisposed || seq != _searchSeq) return;
        final currentRepo = _repo;
        if (currentRepo != null) {
          _searchResults = currentRepo.fuzzySearch(
            q,
            filter: _filter,
            hideNonSpecific: _hideNonSpecific,
            hideSubspecies: _hideSubspecies,
            limit: 40,
          );
        } else {
          _searchResults = const [];
        }
      } finally {
        if (!_isDisposed && seq == _searchSeq) {
          _isSearching = false;
          notifyListeners();
        }
      }
      return;
    }

    // Fallback for in-memory repositories (e.g. unit/widget tests).
    _searchResults = repo.fuzzySearch(
      q,
      filter: _filter,
      hideNonSpecific: _hideNonSpecific,
      hideSubspecies: _hideSubspecies,
      limit: 40,
    );
    _isSearching = false;
    if (!_isDisposed) {
      notifyListeners();
    }
  }

  Future<List<ScannedTaxonMatch>> resolveScannedCandidates(
    List<ScanLookupQuery> queries, {
    bool? hideNonSpecific,
    bool? hideSubspecies,
  }) async {
    final repo = _repo;
    if (queries.isEmpty || repo == null || _isDisposed) {
      return const [];
    }
    final effectiveHideNonSpecific = hideNonSpecific ?? _hideNonSpecific;
    final effectiveHideSubspecies = hideSubspecies ?? _hideSubspecies;

    if (_searchWorker.isRunning) {
      try {
        final results = await _searchWorker.resolveScannedCandidates(
          queries: queries,
          hideNonSpecific: effectiveHideNonSpecific,
          hideSubspecies: effectiveHideSubspecies,
        );
        if (_isDisposed) return const [];
        return results;
      } catch (_) {
        if (_isDisposed) return const [];
        final currentRepo = _repo;
        if (currentRepo == null) return const [];
        return currentRepo.resolveScannedCandidates(
          queries,
          hideNonSpecific: effectiveHideNonSpecific,
          hideSubspecies: effectiveHideSubspecies,
        );
      }
    }

    return repo.resolveScannedCandidates(
      queries,
      hideNonSpecific: effectiveHideNonSpecific,
      hideSubspecies: effectiveHideSubspecies,
    );
  }

  void toggleExpanded(int taxId) {
    final repo = _repo;
    if (repo == null) return;

    if (_expandedIds.contains(taxId)) {
      _expandedIds.remove(taxId);
      _invalidateVisibleRows();
      _pruneCachesIfNeeded();
      notifyListeners();
      return;
    }

    final node = _nodeCache[taxId] ?? repo.getNode(taxId);
    if (node == null || !canExpandNode(node)) return;

    _nodeCache[taxId] = node;
    final children = _getOrLoadChildren(taxId);
    if (children.isEmpty) {
      _childrenCache[taxId] = const [];
      _invalidateVisibleRows();
      notifyListeners();
      return;
    }

    _expandedIds.add(taxId);
    _invalidateVisibleRows();
    _pruneCachesIfNeeded();
    notifyListeners();
  }

  void collapseAll() {
    _expandedIds.clear();
    if (_nodeCache.containsKey(_focusRootTaxId)) {
      final focusChildren = _getOrLoadChildren(_focusRootTaxId);
      if (focusChildren.isNotEmpty) {
        _expandedIds.add(_focusRootTaxId);
      }
    }
    _pruneCaches(forceNodePrune: true);
    _invalidateVisibleRows();
    notifyListeners();
  }

  void collapseSubtree(int taxId) {
    final visited = <int>{};
    var changed = false;

    void removeRecursive(int id) {
      if (!visited.add(id)) return;
      if (_expandedIds.remove(id)) {
        changed = true;
      }
      final children = _childrenCache[id];
      if (children != null) {
        for (final child in children) {
          removeRecursive(child.taxId);
        }
      }
    }

    removeRecursive(taxId);
    if (!changed) return;
    _invalidateVisibleRows();
    notifyListeners();
  }

  void collapseSiblingsOf(int taxId) {
    final repo = _repo;
    if (repo == null) return;
    final lineage = repo.getLineage(taxId);
    if (lineage.isEmpty) return;

    final keep = <int>{};
    for (final node in lineage) {
      if (node.taxId != taxId && _expandedIds.contains(node.taxId)) {
        keep.add(node.taxId);
      }
    }
    // Preserve expansion state inside the target subtree itself.
    final visited = <int>{};
    void keepExpandedSubtree(int id) {
      if (!visited.add(id)) return;
      if (_expandedIds.contains(id)) {
        keep.add(id);
        final children = _childrenCache[id];
        if (children != null) {
          for (final child in children) {
            keepExpandedSubtree(child.taxId);
          }
        }
      }
    }

    keepExpandedSubtree(taxId);
    if (_expandedIds.contains(_focusRootTaxId)) {
      keep.add(_focusRootTaxId);
    }
    _expandedIds
      ..clear()
      ..addAll(keep);
    _invalidateVisibleRows();
    _pruneCachesIfNeeded();
    notifyListeners();
  }

  void focusClade(int taxId) {
    final repo = _repo;
    if (repo == null) return;

    final node = _nodeCache[taxId] ?? repo.getNode(taxId);
    if (node == null) return;
    _nodeCache[taxId] = node;

    final children = _getOrLoadChildren(taxId);
    if (children.isEmpty) {
      _childrenCache[taxId] = const [];
      _invalidateVisibleRows();
      notifyListeners();
      return;
    }

    final lineage = repo.getLineage(taxId);
    for (final ancestor in lineage) {
      _nodeCache[ancestor.taxId] = ancestor;
    }
    _nodeCache[taxId] = node;

    if (taxId == 1) {
      _focusRootTaxId = 1;
      _focusRootLineage = const [];
    } else {
      _focusRootTaxId = taxId;
      _focusRootLineage = List<TaxonNode>.unmodifiable(
        lineage.isNotEmpty ? lineage : [node],
      );
    }

    _expandedIds.add(taxId);

    final currentSelected = _selectedTaxId;
    var selectedInsideFocus = false;
    if (currentSelected != null) {
      if (currentSelected == taxId) {
        selectedInsideFocus = true;
      } else {
        final selectedLineage = repo.getLineage(currentSelected);
        selectedInsideFocus = selectedLineage.any((n) => n.taxId == taxId);
      }
    }

    if (!selectedInsideFocus) {
      _selectionRecordTimer?.cancel();
      _selectedTaxId = taxId;
      _selectedDetails = repo.getTaxonDetails(
        taxId,
        hideNonSpecific: _hideNonSpecific,
        hideSubspecies: _hideSubspecies,
      );
      _pushHistory(taxId);
      _recordRecent(_selectedDetails);
    }

    _invalidateVisibleRows();
    _pruneCachesIfNeeded();
    notifyListeners();
  }

  void resetFocusRoot([int? targetRootTaxId]) {
    final target = targetRootTaxId ?? 1;
    if (target == 1) {
      if (_focusRootTaxId == 1 && _focusRootLineage.isEmpty) return;
      _focusRootTaxId = 1;
      _focusRootLineage = const [];
      final repo = _repo;
      if (repo != null) {
        final root = _nodeCache[1] ?? repo.getNode(1);
        if (root != null) {
          _nodeCache[1] = root;
          final children = _getOrLoadChildren(1);
          if (children.isNotEmpty) {
            _expandedIds.add(1);
          } else {
            _expandedIds.remove(1);
          }
        }
      }
      _invalidateVisibleRows();
      _pruneCachesIfNeeded();
      notifyListeners();
      return;
    }
    focusClade(target);
  }

  void clearSyncError() {
    if (_syncError == null) return;
    _syncError = null;
    notifyListeners();
  }

  void toggleBookmark(TaxonNode node, {String? commonName}) {
    final existingIndex = _bookmarks.indexWhere((b) => b.taxId == node.taxId);
    if (existingIndex >= 0) {
      _bookmarks.removeAt(existingIndex);
    } else {
      String? resolvedCommonName =
          (commonName != null && commonName.trim().isNotEmpty)
              ? commonName.trim()
              : null;
      if (resolvedCommonName == null) {
        if (_selectedDetails?.node.taxId == node.taxId) {
          resolvedCommonName = findPrimaryCommonName(_selectedDetails!.names);
        } else {
          resolvedCommonName = _repo?.getPrimaryCommonName(node.taxId);
        }
      }
      _bookmarks.insert(
        0,
        SavedTaxon(
          taxId: node.taxId,
          scientificName: node.scientificName,
          rank: node.rank,
          commonName: resolvedCommonName,
        ),
      );
    }
    _persistPreferences();
    notifyListeners();
  }

  void clearRecents() {
    if (_recents.isEmpty) return;
    _recents.clear();
    _persistPreferences();
    notifyListeners();
  }

  void setPreferredVoiceModelId(String? modelId) {
    final normalized =
        modelId != null && modelId.trim().isNotEmpty ? modelId.trim() : null;
    if (_preferredVoiceModelId == normalized) return;
    _preferredVoiceModelId = normalized;
    _persistPreferences();
    notifyListeners();
  }

  void setDesktopTreePaneWidth(double? width) {
    final normalized =
        width != null && width.isFinite && width > 0 ? width : null;
    if (_desktopTreePaneWidth == normalized) return;
    _desktopTreePaneWidth = normalized;
    _persistPreferences();
    notifyListeners();
  }

  void setTreeGrabPanEnabled(bool enabled) {
    if (_treeGrabPanEnabled == enabled) return;
    _treeGrabPanEnabled = enabled;
    _persistPreferences();
    notifyListeners();
  }

  void setTreeAutoFollowHorizontal(bool enabled) {
    if (_treeAutoFollowHorizontal == enabled) return;
    _treeAutoFollowHorizontal = enabled;
    _persistPreferences();
    notifyListeners();
  }

  void _recordRecent(TaxonDetails? details) {
    if (details == null) return;
    final node = details.node;
    if (node.taxId == 1) return;
    final commonName = findPrimaryCommonName(details.names);
    _recents.removeWhere((r) => r.taxId == node.taxId);
    _recents.insert(
      0,
      SavedTaxon(
        taxId: node.taxId,
        scientificName: node.scientificName,
        rank: node.rank,
        commonName: commonName,
      ),
    );
    if (_recents.length > _maxRecents) {
      _recents.removeRange(_maxRecents, _recents.length);
    }
    _persistPreferences();
  }

  void _persistPreferences() {
    unawaited(
      _preferencesStore.save(
        UserPreferences(
          bookmarks: List<SavedTaxon>.unmodifiable(_bookmarks),
          recents: List<SavedTaxon>.unmodifiable(_recents),
          preferredVoiceModelId: _preferredVoiceModelId,
          hideNonSpecific: _hideNonSpecific,
          hideSubspecies: _hideSubspecies,
          nameFilter: _filter,
          desktopTreePaneWidth: _desktopTreePaneWidth,
          treeGrabPanEnabled: _treeGrabPanEnabled,
          treeAutoFollowHorizontal: _treeAutoFollowHorizontal,
        ),
      ),
    );
  }

  void _pushHistory(int taxId) {
    if (_historyIndex >= 0 && _history[_historyIndex] == taxId) return;
    if (_historyIndex + 1 < _history.length) {
      _history.removeRange(_historyIndex + 1, _history.length);
    }
    _history.add(taxId);
    _historyIndex = _history.length - 1;
  }

  int? goBack() {
    if (!canGoBack) return null;
    _selectionRecordTimer?.cancel();
    _historyIndex--;
    final taxId = _history[_historyIndex];
    _revealTaxonInternal(
      taxId,
      recordHistory: false,
      clearSearch: false,
      recordRecent: false,
    );
    return taxId;
  }

  int? goForward() {
    if (!canGoForward) return null;
    _selectionRecordTimer?.cancel();
    _historyIndex++;
    final taxId = _history[_historyIndex];
    _revealTaxonInternal(
      taxId,
      recordHistory: false,
      clearSearch: false,
      recordRecent: false,
    );
    return taxId;
  }

  void selectTaxon(
    int taxId, {
    bool recordHistory = true,
    bool recordRecent = true,
    bool debounceRecord = false,
  }) {
    final repo = _repo;
    if (repo == null) return;
    final details = repo.getTaxonDetails(
      taxId,
      hideNonSpecific: _hideNonSpecific,
      hideSubspecies: _hideSubspecies,
    );
    if (details == null) return;

    _selectionRecordTimer?.cancel();
    _nodeCache[details.node.taxId] = details.node;
    _selectedTaxId = taxId;
    _selectedDetails = details;
    if (debounceRecord) {
      if (recordHistory || recordRecent) {
        _selectionRecordTimer = Timer(
          const Duration(milliseconds: 450),
          () {
            if (_isDisposed || _selectedTaxId != taxId) return;
            if (recordHistory) {
              _pushHistory(taxId);
            }
            if (recordRecent && _selectedDetails != null) {
              _recordRecent(_selectedDetails!);
            }
            notifyListeners();
          },
        );
      }
    } else {
      if (recordHistory) {
        _pushHistory(taxId);
      }
      if (recordRecent) {
        _recordRecent(details);
      }
    }
    _pruneCachesIfNeeded();
    notifyListeners();
  }

  void revealTaxon(int taxId, {bool clearSearch = true}) {
    _revealTaxonInternal(
      taxId,
      recordHistory: true,
      clearSearch: clearSearch,
      recordRecent: true,
    );
  }

  bool _clearSearchState() {
    final hadActiveTimer = _searchDebounce?.isActive ?? false;
    _searchDebounce?.cancel();
    final changed = hadActiveTimer ||
        _isSearching ||
        _query.isNotEmpty ||
        _searchResults.isNotEmpty;
    _searchSeq++;
    _isSearching = false;
    _query = '';
    _searchResults = const [];
    return changed;
  }

  void _revealTaxonInternal(
    int taxId, {
    required bool recordHistory,
    required bool clearSearch,
    required bool recordRecent,
  }) {
    final repo = _repo;
    if (repo == null) {
      if (clearSearch && _clearSearchState()) {
        notifyListeners();
      }
      return;
    }

    final details = repo.getTaxonDetails(
      taxId,
      hideNonSpecific: _hideNonSpecific,
      hideSubspecies: _hideSubspecies,
    );
    if (details == null) {
      if (clearSearch && _clearSearchState()) {
        notifyListeners();
      }
      return;
    }

    _selectionRecordTimer?.cancel();
    final lineage = details.lineage;
    if (_focusRootTaxId != 1 &&
        !lineage.any((n) => n.taxId == _focusRootTaxId)) {
      _focusRootTaxId = 1;
      _focusRootLineage = const [];
    }

    _nodeCache[details.node.taxId] = details.node;
    for (final node in lineage) {
      _nodeCache[node.taxId] = node;
    }

    for (int i = 0; i < lineage.length - 1; i++) {
      final ancestor = lineage[i];
      final nextNode = lineage[i + 1];
      _nodeCache[ancestor.taxId] = ancestor;
      _nodeCache[nextNode.taxId] = nextNode;
      _expandedIds.add(ancestor.taxId);

      final existingChildren = _getOrLoadChildren(ancestor.taxId);
      if (!existingChildren.any((c) => c.taxId == nextNode.taxId)) {
        final merged = <TaxonNode>[...existingChildren, nextNode]
          ..sort((a, b) {
            final cmp = a.scientificName
                .toLowerCase()
                .compareTo(b.scientificName.toLowerCase());
            if (cmp != 0) return cmp;
            return a.taxId.compareTo(b.taxId);
          });
        _childrenCache[ancestor.taxId] = List<TaxonNode>.unmodifiable(merged);
      }
    }

    _invalidateVisibleRows();

    _selectedTaxId = taxId;
    _selectedDetails = details;
    if (recordHistory) {
      _pushHistory(taxId);
    }
    if (recordRecent) {
      _recordRecent(details);
    }
    if (clearSearch) {
      _clearSearchState();
    }
    _pruneCachesIfNeeded();
    notifyListeners();
  }

  Future<SyncResult> syncFromNcbi({
    bool force = false,
    bool? compactImport,
  }) async {
    if (_isSyncing) {
      return const SyncResult(outcome: SyncOutcome.alreadyRunning);
    }
    final dbPath = _status?.dbPath;
    if (dbPath == null || dbPath.isEmpty) {
      return const SyncResult(
        outcome: SyncOutcome.failed,
        message: 'Database path is not initialized.',
      );
    }

    final effectiveCompact = compactImport ?? _status?.compactImport ?? false;

    _isSyncing = true;
    _syncError = null;
    _syncProgress = const IngestProgress(
      stage: IngestStage.checking,
      message: 'Checking NCBI for updates...',
    );
    notifyListeners();

    try {
      try {
        await _keepScreenOnHandler(true);
      } catch (_) {}

      final check = await _syncService.checkForUpdate(
        _status ?? DatabaseStatus(exists: false, dbPath: dbPath),
      );

      if (!force && !check.updateAvailable && hasDatabase) {
        _syncProgress = const IngestProgress(
          stage: IngestStage.done,
          message: 'Taxonomy database is already up to date.',
          fraction: 1.0,
        );
        return const SyncResult(
          outcome: SyncOutcome.upToDate,
          message: 'Taxonomy database is already up to date.',
        );
      }

      await _syncService.downloadAndBuildDatabase(
        dbPath: dbPath,
        compactImport: effectiveCompact,
        etag: check.etag,
        lastModified: check.lastModified,
        onProgress: (p) {
          _syncProgress = p;
          if (!_isDisposed) {
            notifyListeners();
          }
        },
        onBeforeSwap: () async {
          await _searchWorker.close();
          final r = _repo;
          _repo = null;
          r?.close();
        },
      );

      final opened = TaxonomyRepository.openFile(dbPath);
      final openedStatus = opened.getStatus();
      if (!openedStatus.exists || openedStatus.nodeCount == 0) {
        opened.close();
        throw StateError('Built database is missing or empty.');
      }
      _repo = opened;
      _status = openedStatus;
      _loadInitialTree();
      await _searchWorker.start(dbPath);
      if (_isDisposed) {
        await _searchWorker.close();
        final r = _repo;
        _repo = null;
        r?.close();
        return const SyncResult(
          outcome: SyncOutcome.failed,
          message: 'Controller disposed during sync.',
        );
      }

      if (_query.trim().isNotEmpty) {
        await _runSearch();
      } else {
        _searchDebounce?.cancel();
        _searchSeq++;
        _isSearching = false;
        _searchResults = const [];
      }

      return SyncResult(
        outcome: SyncOutcome.updated,
        message: 'Database updated (${_status?.nodeCount ?? 0} taxa).',
        nodeCount: _status?.nodeCount,
        nameCount: _status?.nameCount,
      );
    } catch (e) {
      _syncError = _formatSyncError(e);
      if (_repo == null && !_isDisposed && File(dbPath).existsSync()) {
        TaxonomyRepository? reopened;
        try {
          reopened = TaxonomyRepository.openFile(dbPath);
          final reopenedStatus = reopened.getStatus();
          if (!reopenedStatus.exists || reopenedStatus.nodeCount == 0) {
            reopened.close();
            reopened = null;
          } else {
            _repo = reopened;
            _status = reopenedStatus;
            if (_nodeCache.isEmpty) {
              _loadInitialTree();
            }
            await _searchWorker.start(dbPath);
            if (_isDisposed) {
              await _searchWorker.close();
              final r = _repo;
              _repo = null;
              r?.close();
            }
          }
        } catch (_) {
          try {
            reopened?.close();
          } catch (_) {}
          _repo = null;
        }
      }
      if (_repo == null) {
        await _searchWorker.close();
        _status = DatabaseStatus(exists: false, dbPath: dbPath);
        _resetDatabaseState();
      }
      return SyncResult(
        outcome: SyncOutcome.failed,
        message: _syncError,
      );
    } finally {
      try {
        await _keepScreenOnHandler(false);
      } catch (_) {}
      _isSyncing = false;
      if (!_isDisposed) {
        notifyListeners();
      }
    }
  }

  static String _formatSyncError(Object error) {
    if (error is HttpException) {
      return error.message;
    }
    var msg = '$error'.trim();
    const prefixes = ['Bad state: ', 'Exception: ', 'StateError: '];
    var stripped = true;
    while (stripped) {
      stripped = false;
      for (final prefix in prefixes) {
        if (msg.startsWith(prefix)) {
          msg = msg.substring(prefix.length).trimLeft();
          stripped = true;
        }
      }
    }
    final firstLine = msg.split('\n').first.trim();
    return firstLine.isNotEmpty ? firstLine : 'Database sync failed.';
  }

  @override
  void dispose() {
    _isDisposed = true;
    _searchDebounce?.cancel();
    _selectionRecordTimer?.cancel();
    unawaited(_searchWorker.close());
    final r = _repo;
    _repo = null;
    r?.close();
    _syncService.dispose();
    super.dispose();
  }
}
