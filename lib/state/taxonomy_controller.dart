import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../data/models.dart';
import '../data/ncbi_sync_service.dart';
import '../data/taxon_filter.dart';
import '../data/taxonomy_database.dart';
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
  })  : _repo = repository,
        _syncService = syncService ?? NcbiSyncService(),
        _preferencesStore = preferencesStore ??
            UserPreferencesStore(inMemory: repository != null),
        _keepScreenOnHandler = keepScreenOnHandler ?? _defaultKeepAwake;

  static Future<void> _defaultKeepAwake(bool enabled) async {
    await AndroidPlatformBridge.setKeepScreenOn(enabled);
    await MacosPlatformBridge.setPreventSleep(enabled);
  }

  static const int _maxRecents = 12;

  TaxonomyRepository? _repo;
  final NcbiSyncService _syncService;
  final UserPreferencesStore _preferencesStore;
  final Future<void> Function(bool enabled) _keepScreenOnHandler;
  final SearchWorker _searchWorker = SearchWorker();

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
    if (taxon.childCount <= 0) return false;
    if (_hideSubspecies) {
      final rank = taxon.rank.trim().toLowerCase();
      if (rank == 'species' || isInfraspecificRank(rank)) return false;
    }
    return true;
  }

  Map<int, TaxonNode> get nodeCache => _nodeCache;
  Map<int, List<TaxonNode>> get childrenCache => _childrenCache;
  Set<int> get expandedIds => _expandedIds;
  bool get canGoBack => _historyIndex > 0;
  bool get canGoForward =>
      _historyIndex >= 0 && _historyIndex < _history.length - 1;
  TaxonNode? get previousHistoryNode => canGoBack
      ? (_nodeCache[_history[_historyIndex - 1]] ??
          _repo?.getNode(_history[_historyIndex - 1]))
      : null;
  TaxonNode? get nextHistoryNode => canGoForward
      ? (_nodeCache[_history[_historyIndex + 1]] ??
          _repo?.getNode(_history[_historyIndex + 1]))
      : null;
  int? get selectedTaxId => _selectedTaxId;
  TaxonDetails? get selectedDetails => _selectedDetails;

  Future<void> init() async {
    _isInitializing = true;
    notifyListeners();

    try {
      final prefs = await _preferencesStore.load();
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

      final dir = await getApplicationSupportDirectory();
      final dbPath = p.join(dir.path, 'taxonomy.db');
      if (File(dbPath).existsSync()) {
        _repo = TaxonomyRepository.openFile(dbPath);
        _status = _repo!.getStatus();
        _loadInitialTree();
        await _searchWorker.start(dbPath);
      } else {
        _status = DatabaseStatus(exists: false, dbPath: dbPath);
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
    _expandedIds.add(1);
    final rootChildren = repo.getChildren(
      1,
      hideNonSpecific: _hideNonSpecific,
      hideSubspecies: _hideSubspecies,
    );
    _childrenCache[1] = rootChildren;
    for (final c in rootChildren) {
      _nodeCache[c.taxId] = c;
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
      _runSearch();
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
      for (final expandedId in _expandedIds) {
        final children = repo.getChildren(
          expandedId,
          hideNonSpecific: _hideNonSpecific,
          hideSubspecies: _hideSubspecies,
        );
        _childrenCache[expandedId] = children;
        for (final c in children) {
          _nodeCache[c.taxId] = c;
        }
      }
      _invalidateVisibleRows();
      if (_selectedTaxId != null) {
        _selectedDetails = repo.getTaxonDetails(
          _selectedTaxId!,
          hideNonSpecific: _hideNonSpecific,
          hideSubspecies: _hideSubspecies,
        );
      }
      if (_query.trim().isNotEmpty) {
        _runSearch();
        return;
      }
    }
    notifyListeners();
  }

  Future<void> _runSearch() async {
    final repo = _repo;
    final q = _query.trim();
    final seq = ++_searchSeq;
    if (repo == null || q.isEmpty) {
      _isSearching = false;
      _searchResults = const [];
      notifyListeners();
      return;
    }

    if (_searchWorker.isRunning) {
      _isSearching = true;
      notifyListeners();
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
    notifyListeners();
  }

  void toggleExpanded(int taxId) {
    final repo = _repo;
    if (repo == null) return;

    if (_expandedIds.contains(taxId)) {
      _expandedIds.remove(taxId);
      _invalidateVisibleRows();
      notifyListeners();
      return;
    }

    final node = _nodeCache[taxId] ?? repo.getNode(taxId);
    if (node != null && !canExpandNode(node)) return;

    if (node != null) {
      _nodeCache[taxId] = node;
    }
    _expandedIds.add(taxId);
    if (!_childrenCache.containsKey(taxId)) {
      final children = repo.getChildren(
        taxId,
        hideNonSpecific: _hideNonSpecific,
        hideSubspecies: _hideSubspecies,
      );
      _childrenCache[taxId] = children;
      for (final c in children) {
        _nodeCache[c.taxId] = c;
      }
    }
    _invalidateVisibleRows();
    notifyListeners();
  }

  void collapseAll() {
    _expandedIds.clear();
    if (_nodeCache.containsKey(_focusRootTaxId)) {
      _expandedIds.add(_focusRootTaxId);
    }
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
      if (node.taxId != taxId) {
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
    if (_nodeCache.containsKey(_focusRootTaxId)) {
      keep.add(_focusRootTaxId);
    }
    _expandedIds
      ..clear()
      ..addAll(keep);
    _invalidateVisibleRows();
    notifyListeners();
  }

  void focusClade(int taxId) {
    final repo = _repo;
    if (repo == null) return;

    final node = _nodeCache[taxId] ?? repo.getNode(taxId);
    if (node == null) return;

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

    if (canExpandNode(node)) {
      _expandedIds.add(taxId);
      if (!_childrenCache.containsKey(taxId)) {
        final children = repo.getChildren(
          taxId,
          hideNonSpecific: _hideNonSpecific,
          hideSubspecies: _hideSubspecies,
        );
        _childrenCache[taxId] = children;
        for (final c in children) {
          _nodeCache[c.taxId] = c;
        }
      }
    }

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
          if (canExpandNode(root)) {
            _expandedIds.add(1);
            if (!_childrenCache.containsKey(1)) {
              final children = repo.getChildren(
                1,
                hideNonSpecific: _hideNonSpecific,
                hideSubspecies: _hideSubspecies,
              );
              _childrenCache[1] = children;
              for (final c in children) {
                _nodeCache[c.taxId] = c;
              }
            }
          }
        }
      }
      _invalidateVisibleRows();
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
      final resolvedCommonName =
          (commonName != null && commonName.trim().isNotEmpty)
              ? commonName.trim()
              : (_selectedDetails?.node.taxId == node.taxId
                    ? findPrimaryCommonName(_selectedDetails!.names)
                    : null);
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
    _selectionRecordTimer?.cancel();
    final repo = _repo;
    if (repo == null) return;
    _selectedTaxId = taxId;
    _selectedDetails = repo.getTaxonDetails(
      taxId,
      hideNonSpecific: _hideNonSpecific,
      hideSubspecies: _hideSubspecies,
    );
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
      if (recordRecent && _selectedDetails != null) {
        _recordRecent(_selectedDetails!);
      }
    }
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

  void _revealTaxonInternal(
    int taxId, {
    required bool recordHistory,
    required bool clearSearch,
    required bool recordRecent,
  }) {
    _selectionRecordTimer?.cancel();
    final repo = _repo;
    if (repo == null) return;

    final lineage = repo.getLineage(taxId);
    if (_focusRootTaxId != 1 &&
        !lineage.any((n) => n.taxId == _focusRootTaxId)) {
      _focusRootTaxId = 1;
      _focusRootLineage = const [];
    }
    for (final ancestor in lineage) {
      _nodeCache[ancestor.taxId] = ancestor;
      if (ancestor.taxId != taxId && canExpandNode(ancestor)) {
        _expandedIds.add(ancestor.taxId);
        if (!_childrenCache.containsKey(ancestor.taxId)) {
          final children = repo.getChildren(
            ancestor.taxId,
            hideNonSpecific: _hideNonSpecific,
            hideSubspecies: _hideSubspecies,
          );
          _childrenCache[ancestor.taxId] = children;
          for (final c in children) {
            _nodeCache[c.taxId] = c;
          }
        }
      }
    }
    _invalidateVisibleRows();

    _selectedTaxId = taxId;
    _selectedDetails = repo.getTaxonDetails(
      taxId,
      hideNonSpecific: _hideNonSpecific,
      hideSubspecies: _hideSubspecies,
    );
    if (recordHistory) {
      _pushHistory(taxId);
    }
    if (recordRecent) {
      _recordRecent(_selectedDetails);
    }
    if (clearSearch) {
      _query = '';
      _searchResults = const [];
    }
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
          _repo?.close();
          _repo = null;
        },
      );

      _repo = TaxonomyRepository.openFile(dbPath);
      _status = _repo!.getStatus();
      _loadInitialTree();
      await _searchWorker.start(dbPath);

      return SyncResult(
        outcome: SyncOutcome.updated,
        message: 'Database updated (${_status?.nodeCount ?? 0} taxa).',
        nodeCount: _status?.nodeCount,
        nameCount: _status?.nameCount,
      );
    } catch (e) {
      _syncError = _formatSyncError(e);
      if (_repo == null && File(dbPath).existsSync()) {
        _repo = TaxonomyRepository.openFile(dbPath);
        _status = _repo!.getStatus();
        await _searchWorker.start(dbPath);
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
    _searchWorker.close();
    _repo?.close();
    _syncService.dispose();
    super.dispose();
  }
}
