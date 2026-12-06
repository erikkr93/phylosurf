import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'data/models.dart';
import 'services/android_platform_bridge.dart';
import 'services/kitten_model_manager.dart';
import 'services/kitten_taxon_speech_service.dart';
import 'services/macos_platform_bridge.dart';
import 'services/taxon_speech_service.dart';
import 'state/taxonomy_controller.dart';
import 'utils/external_links.dart';
import 'utils/platform_shortcuts.dart';
import 'widgets/desktop_search_popover.dart';
import 'widgets/mobile_sheets.dart';
import 'widgets/taxon_inspector_view.dart';
import 'widgets/tree_pan_surface.dart';

const List<String> _kStarterSearchExamples = [
  'Homo sapiens',
  'Escherichia coli',
  'Arabidopsis thaliana',
  'Saccharomyces cerevisiae',
];

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
  runApp(const NcbiTaxonomyApp());
}

class NcbiTaxonomyApp extends StatelessWidget {
  const NcbiTaxonomyApp({
    super.key,
    this.controller,
    this.uriLauncher,
    this.speechService,
  });

  final TaxonomyController? controller;
  final Future<bool> Function(Uri uri)? uriLauncher;
  final TaxonSpeechService? speechService;

  ThemeData _buildTheme(
    Brightness brightness, {
    required bool isDesktop,
    required bool isMac,
  }) {
    final colorScheme = ColorScheme.fromSeed(
      seedColor: brightness == Brightness.light
          ? const Color(0xFF0F766E)
          : const Color(0xFF2DD4BF),
      brightness: brightness,
    );
    return ThemeData(
      colorScheme: colorScheme,
      visualDensity: VisualDensity.adaptivePlatformDensity,
      snackBarTheme: isDesktop
          ? SnackBarThemeData(
              behavior: SnackBarBehavior.floating,
              width: 420,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(10),
              ),
            )
          : null,
      dialogTheme: isDesktop
          ? DialogThemeData(
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(14),
                side: BorderSide(color: colorScheme.outlineVariant),
              ),
            )
          : null,
      tooltipTheme: isDesktop
          ? const TooltipThemeData(
              waitDuration: Duration(milliseconds: 500),
            )
          : null,
      scrollbarTheme: isDesktop
          ? ScrollbarThemeData(
              thickness: WidgetStatePropertyAll(isMac ? 6.0 : 8.0),
              radius: const Radius.circular(4),
              crossAxisMargin: 2.0,
              mainAxisMargin: 2.0,
            )
          : null,
      useMaterial3: true,
    );
  }

  @override
  Widget build(BuildContext context) {
    final isDesktop = isDesktopPlatform;
    final isMac = isMacOSPlatform;

    return MaterialApp(
      title: 'PhyloSurf',
      debugShowCheckedModeBanner: false,
      theme: _buildTheme(
        Brightness.light,
        isDesktop: isDesktop,
        isMac: isMac,
      ),
      darkTheme: _buildTheme(
        Brightness.dark,
        isDesktop: isDesktop,
        isMac: isMac,
      ),
      themeMode: ThemeMode.system,
      home: TaxonomyHomePage(
        controller: controller,
        uriLauncher: uriLauncher,
        speechService: speechService,
      ),
    );
  }
}

class TaxonomyHomePage extends StatefulWidget {
  const TaxonomyHomePage({
    super.key,
    this.controller,
    this.uriLauncher,
    this.speechService,
  });

  final TaxonomyController? controller;
  final Future<bool> Function(Uri uri)? uriLauncher;
  final TaxonSpeechService? speechService;

  @override
  State<TaxonomyHomePage> createState() => _TaxonomyHomePageState();
}

class _TaxonomyHomePageState extends State<TaxonomyHomePage> {
  static const double _desktopTreeBaseRowExtent = 28.0;
  static const double _desktopTreeIndent = 12.0;
  static const double _mobileTreeBaseRowExtent = 44.0;
  static const double _mobileTreeIndent = 14.0;

  late final TaxonomyController _controller;
  late final bool _ownsController;
  late final TaxonSpeechService _speechService;
  late final bool _ownsSpeechService;
  int? _lastSelectedTaxId;
  bool _syncedVoicePreference = false;
  bool _hasRequestedInitialTreeFocus = false;

  final TextEditingController _searchController = TextEditingController();
  final FocusNode _searchFocusNode = FocusNode(debugLabel: 'TaxonomySearch');
  final OverlayPortalController _searchPortalController =
      OverlayPortalController();
  final FocusNode _treeFocusNode = FocusNode(debugLabel: 'TaxonomyTree');
  final ScrollController _treeScrollController = ScrollController();
  final ScrollController _treeHorizontalScrollController = ScrollController();
  final FocusNode _inspectorFocusNode =
      FocusNode(debugLabel: 'TaxonomyInspector');
  final ScrollController _inspectorScrollController = ScrollController();

  late bool _compactImport;
  int _mobileTabIndex = 0;
  double _activeTreeRowExtent = _desktopTreeBaseRowExtent;
  double _activeTreeIndent = _desktopTreeIndent;
  double? _liveTreePaneWidth;
  bool _isResizingDivider = false;
  bool _isHoveringDivider = false;
  int _topVisibleTreeIndex = 0;
  String _typeAheadBuffer = '';
  Timer? _typeAheadTimer;
  int? _lastTreeTapTaxId;
  DateTime? _lastTreeTapTime;
  bool _spacePanUsed = false;
  bool _ignoreNextTreeTap = false;
  bool _wasEditableTextFocused = false;
  Object? _lastMacOsMenuSignature;
  List<PlatformMenuItem>? _cachedMacOsMenus;

  @override
  void initState() {
    super.initState();
    _compactImport = !kIsWeb &&
        (defaultTargetPlatform == TargetPlatform.android ||
            defaultTargetPlatform == TargetPlatform.iOS);
    _ownsController = widget.controller == null;
    _controller = widget.controller ?? TaxonomyController();
    _ownsSpeechService = widget.speechService == null;
    _speechService = widget.speechService ?? KittenTaxonSpeechService();
    _lastSelectedTaxId = _controller.selectedTaxId;
    _controller.addListener(_onControllerChanged);
    _treeScrollController.addListener(_onTreeScrollChanged);
    _treeFocusNode.addListener(_onPaneFocusChanged);
    _inspectorFocusNode.addListener(_onPaneFocusChanged);
    FocusManager.instance.addListener(_onGlobalFocusChanged);
    _controller.init();
  }

  void _onPaneFocusChanged() {
    if (mounted) setState(() {});
  }

  void _onGlobalFocusChanged() {
    final nowEditable = _isEditableTextFocused();
    if (nowEditable != _wasEditableTextFocused) {
      _wasEditableTextFocused = nowEditable;
      if (mounted && isMacOSPlatform) {
        setState(() {});
      }
    }
  }

  void _syncMacOsWindowTitle() {
    if (!isMacOSPlatform) return;
    final node = _controller.selectedDetails?.node;
    final title = (node == null || node.taxId == 1)
        ? 'PhyloSurf'
        : '${node.scientificName} — PhyloSurf';
    unawaited(MacosPlatformBridge.setWindowTitle(title));
  }

  void _onTreeScrollChanged() {
    if (!_treeScrollController.hasClients || _activeTreeRowExtent <= 0) return;
    final topIdx =
        (_treeScrollController.offset / _activeTreeRowExtent).floor();
    if (topIdx != _topVisibleTreeIndex && mounted) {
      setState(() => _topVisibleTreeIndex = topIdx);
    }
  }

  void _onControllerChanged() {
    if (_controller.query.isEmpty && _searchController.text.isNotEmpty) {
      _searchController.clear();
    } else if (_controller.query.isNotEmpty &&
        _searchController.text != _controller.query) {
      _searchController.value = TextEditingValue(
        text: _controller.query,
        selection: TextSelection.collapsed(offset: _controller.query.length),
      );
    }

    if (_controller.selectedTaxId != _lastSelectedTaxId) {
      _lastSelectedTaxId = _controller.selectedTaxId;
      _syncMacOsWindowTitle();
      if (_speechService.isSpeaking || _speechService.isPreparing) {
        unawaited(_speechService.stop());
      }
    }

    if (!_syncedVoicePreference &&
        !_controller.isInitializing &&
        _ownsSpeechService) {
      _syncedVoicePreference = true;
      final preferredId = _controller.preferredVoiceModelId;
      final speech = _speechService;
      if (speech is KittenTaxonSpeechService &&
          preferredId == KittenModelCatalog.nanoV08Int8.id) {
        unawaited(speech.switchModelSpec(KittenModelCatalog.nanoV08Int8));
      }
    }

    if (!_hasRequestedInitialTreeFocus &&
        !_controller.isInitializing &&
        _controller.hasDatabase) {
      _hasRequestedInitialTreeFocus = true;
      _syncMacOsWindowTitle();
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _isWideViewport(MediaQuery.sizeOf(context))) {
          _treeFocusNode.requestFocus();
        }
      });
    }

    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _typeAheadTimer?.cancel();
    FocusManager.instance.removeListener(_onGlobalFocusChanged);
    _controller.removeListener(_onControllerChanged);
    _treeScrollController.removeListener(_onTreeScrollChanged);
    _treeFocusNode.removeListener(_onPaneFocusChanged);
    _inspectorFocusNode.removeListener(_onPaneFocusChanged);
    if (_ownsController) {
      _controller.dispose();
    }
    if (_ownsSpeechService) {
      _speechService.dispose();
    }
    _searchController.dispose();
    _searchFocusNode.dispose();
    _treeFocusNode.dispose();
    _treeScrollController.dispose();
    _treeHorizontalScrollController.dispose();
    _inspectorFocusNode.dispose();
    _inspectorScrollController.dispose();
    super.dispose();
  }

  bool _isWideViewport(Size size) => size.width >= 720 && size.height >= 480;

  bool _isEditableTextFocused() {
    if (_searchFocusNode.hasFocus) return true;
    final primary = FocusManager.instance.primaryFocus;
    final ctx = primary?.context;
    if (ctx == null) return false;
    if (ctx.widget is EditableText) return true;
    return ctx.findAncestorWidgetOfExactType<EditableText>() != null;
  }

  int get _activeFilterCount {
    var count = 0;
    if (_controller.hideNonSpecific) count++;
    if (_controller.hideSubspecies) count++;
    if (_controller.filter != NameFilter.all) count++;
    return count;
  }

  bool _isCurrentPrimaryRoute() => ModalRoute.of(context)?.isCurrent ?? true;

  void _openSettingsDialog() {
    if (!_controller.hasDatabase || !_isCurrentPrimaryRoute()) return;
    if (_searchPortalController.isShowing) {
      _searchPortalController.hide();
    }
    showDatabaseAndVoiceSheet(
      context: context,
      controller: _controller,
      speechService: _speechService,
      onRunDbSync: _runDbSync,
      isDesktop: true,
    );
  }

  void _openBookmarksDialog() {
    if (!_controller.hasDatabase || !_isCurrentPrimaryRoute()) return;
    if (_searchPortalController.isShowing) {
      _searchPortalController.hide();
    }
    showDesktopBookmarksDialog(
      context: context,
      controller: _controller,
      onRevealTaxon: (taxId) => _revealAndScroll(
        taxId,
        clearSearch: false,
      ),
    );
  }

  void _focusDesktopSearch() {
    if (!_controller.hasDatabase || !_isCurrentPrimaryRoute()) return;
    _searchFocusNode.requestFocus();
    if (_searchController.text.isNotEmpty) {
      _searchController.selection = TextSelection(
        baseOffset: 0,
        extentOffset: _searchController.text.length,
      );
    }
    if (!_searchPortalController.isShowing) {
      _searchPortalController.show();
    }
  }

  void _navigateHistoryBack({required bool isWide}) {
    if (_searchPortalController.isShowing) {
      _searchPortalController.hide();
    }
    final taxId = _controller.goBack();
    if (taxId != null) {
      _scrollTreeToTaxon(taxId);
      if (isWide) _treeFocusNode.requestFocus();
    }
  }

  void _navigateHistoryForward({required bool isWide}) {
    if (_searchPortalController.isShowing) {
      _searchPortalController.hide();
    }
    final taxId = _controller.goForward();
    if (taxId != null) {
      _scrollTreeToTaxon(taxId);
      if (isWide) _treeFocusNode.requestFocus();
    }
  }

  void _focusSelectedClade() {
    final node = _controller.selectedDetails?.node;
    if (node == null ||
        !_controller.canExpandNode(node) ||
        node.taxId == _controller.focusRootTaxId) {
      return;
    }
    _controller.focusClade(node.taxId);
    if (_treeHorizontalScrollController.hasClients) {
      _treeHorizontalScrollController.jumpTo(0);
    }
    _treeFocusNode.requestFocus();
  }

  void _resetCladeFocus() {
    if (!_controller.isCladeFocused) return;
    _controller.resetFocusRoot();
    if (_controller.selectedTaxId != null) {
      _scrollTreeToTaxon(_controller.selectedTaxId!);
    }
    _treeFocusNode.requestFocus();
  }

  void _handleMacOsCloseWindow() {
    if (Navigator.of(context).canPop()) {
      Navigator.of(context).maybePop();
      return;
    }
    if (_searchPortalController.isShowing) {
      _searchPortalController.hide();
      _treeFocusNode.requestFocus();
      return;
    }
    unawaited(MacosPlatformBridge.closeWindow());
  }

  void _toggleSelectedBookmark() {
    final details = _controller.selectedDetails;
    if (details == null) return;
    HapticFeedback.selectionClick();
    final commonName = findPrimaryCommonName(details.names);
    _controller.toggleBookmark(details.node, commonName: commonName);
  }

  void _pronounceSelected() {
    final node = _controller.selectedDetails?.node;
    if (node == null) return;
    _toggleSpeakTaxon(context, node.scientificName);
  }

  void _copySelectedScientificName() {
    final node = _controller.selectedDetails?.node;
    if (node == null) return;
    Clipboard.setData(ClipboardData(text: node.scientificName))
        .catchError((_) {});
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(content: Text('Copied "${node.scientificName}"')),
      );
  }

  void _copySelectedTaxId() {
    final node = _controller.selectedDetails?.node;
    if (node == null) return;
    Clipboard.setData(ClipboardData(text: '${node.taxId}')).catchError((_) {});
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text('Copied TaxID ${node.taxId}')));
  }

  void _copySelectedLineage() {
    final details = _controller.selectedDetails;
    if (details == null) return;
    final lineageText = formatLineageText(details.lineage);
    if (lineageText.isEmpty) return;
    Clipboard.setData(ClipboardData(text: lineageText)).catchError((_) {});
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(const SnackBar(content: Text('Copied full lineage')));
  }

  void _copySelectedSummary() {
    final details = _controller.selectedDetails;
    if (details == null) return;
    final text = buildShareTaxonText(details);
    Clipboard.setData(ClipboardData(text: text)).catchError((_) {});
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text('Copied summary for "${details.node.scientificName}"'),
        ),
      );
  }

  void _locateSelectedInTree({required bool isWide}) {
    final taxId = _controller.selectedTaxId;
    if (taxId == null) return;
    _controller.revealTaxon(taxId, clearSearch: false);
    _scrollTreeToTaxon(taxId);
    if (isWide) _treeFocusNode.requestFocus();
  }

  void _collapseAllTreeBranches({required bool isWide}) {
    if (_controller.expandedIds.length <= 1) return;
    HapticFeedback.selectionClick();
    _controller.collapseAll();
    if (_treeHorizontalScrollController.hasClients) {
      _treeHorizontalScrollController.jumpTo(0);
    }
    if (isWide) _treeFocusNode.requestFocus();
  }

  void _handleGlobalEscape({required bool isWide}) {
    if (!isWide) return;
    if (_searchPortalController.isShowing) {
      _searchPortalController.hide();
      _treeFocusNode.requestFocus();
      return;
    }
    if (_controller.query.trim().isNotEmpty) {
      _searchController.clear();
      _controller.setQuery('');
      _treeFocusNode.requestFocus();
      return;
    }
    if (_typeAheadBuffer.isNotEmpty) {
      _typeAheadBuffer = '';
      _typeAheadTimer?.cancel();
      return;
    }
    if (_controller.isCladeFocused) {
      _resetCladeFocus();
    }
  }

  void _toggleTreeInspectorFocus() {
    if (_treeFocusNode.hasFocus) {
      _inspectorFocusNode.requestFocus();
    } else {
      _treeFocusNode.requestFocus();
    }
  }

  void _handleGlobalPointerDown(PointerDownEvent event, {required bool isWide}) {
    if (!_controller.hasDatabase) return;
    if ((event.buttons & kBackMouseButton) != 0 && _controller.canGoBack) {
      _navigateHistoryBack(isWide: isWide);
    } else if ((event.buttons & kForwardMouseButton) != 0 &&
        _controller.canGoForward) {
      _navigateHistoryForward(isWide: isWide);
    }
  }

  /// Handles single-key and non-macOS Alt+Arrow shortcuts only when no
  /// `EditableText` has focus, returning `KeyEventResult.ignored` otherwise so
  /// typing `'p'`, `'/'`, or macOS `Option+←/→` word-navigation is never stolen.
  KeyEventResult _handleGlobalFallbackKeyEvent(
    KeyEvent event, {
    required bool isWide,
    required bool isMac,
  }) {
    if (!isWide || event is! KeyDownEvent || _isEditableTextFocused()) {
      return KeyEventResult.ignored;
    }
    if (!_isCurrentPrimaryRoute()) {
      return KeyEventResult.ignored;
    }

    final key = event.logicalKey;
    final hw = HardwareKeyboard.instance;
    final isCtrl = hw.isControlPressed;
    final isMeta = hw.isMetaPressed;
    final isAlt = hw.isAltPressed;
    final isShift = hw.isShiftPressed;

    if (!isCtrl && !isMeta && !isAlt && !isShift) {
      if (key == LogicalKeyboardKey.slash) {
        _focusDesktopSearch();
        return KeyEventResult.handled;
      }
      if (key == LogicalKeyboardKey.keyP) {
        _pronounceSelected();
        return KeyEventResult.handled;
      }
    }

    if (!isMac && isAlt && !isCtrl && !isMeta && !isShift) {
      if (key == LogicalKeyboardKey.arrowLeft) {
        _navigateHistoryBack(isWide: true);
        return KeyEventResult.handled;
      }
      if (key == LogicalKeyboardKey.arrowRight) {
        _navigateHistoryForward(isWide: true);
        return KeyEventResult.handled;
      }
    }

    return KeyEventResult.ignored;
  }

  Map<ShortcutActivator, VoidCallback> _buildGlobalShortcuts({
    required bool isWide,
    required bool isMac,
  }) {
    if (!isWide) return const {};

    final bindings = <ShortcutActivator, VoidCallback>{
      const SingleActivator(LogicalKeyboardKey.escape): () =>
          _handleGlobalEscape(isWide: true),
      const SingleActivator(LogicalKeyboardKey.browserBack): () =>
          _navigateHistoryBack(isWide: true),
      const SingleActivator(LogicalKeyboardKey.browserForward): () =>
          _navigateHistoryForward(isWide: true),
      const SingleActivator(LogicalKeyboardKey.f6): _toggleTreeInspectorFocus,
    };

    // On macOS, `PlatformMenuBar` natively wires the `⌘` shortcuts below so
    // Cocoa's MainMenu doesn't swallow them and they never double-fire.
    if (!isMac) {
      bindings.addAll({
        const SingleActivator(LogicalKeyboardKey.keyK, control: true):
            _focusDesktopSearch,
        const SingleActivator(LogicalKeyboardKey.keyF, control: true):
            _focusDesktopSearch,
        const SingleActivator(LogicalKeyboardKey.keyB, control: true):
            _toggleSelectedBookmark,
        const SingleActivator(LogicalKeyboardKey.keyD, control: true):
            _toggleSelectedBookmark,
        const SingleActivator(
          LogicalKeyboardKey.keyB,
          control: true,
          shift: true,
        ): _openBookmarksDialog,
        const SingleActivator(
          LogicalKeyboardKey.keyP,
          control: true,
          shift: true,
        ): _pronounceSelected,
        const SingleActivator(
          LogicalKeyboardKey.keyC,
          control: true,
          shift: true,
        ): _copySelectedScientificName,
        const SingleActivator(
          LogicalKeyboardKey.keyI,
          control: true,
          shift: true,
        ): _copySelectedTaxId,
        const SingleActivator(
          LogicalKeyboardKey.keyL,
          control: true,
          shift: true,
        ): _copySelectedLineage,
        const SingleActivator(LogicalKeyboardKey.keyL, control: true): () =>
            _locateSelectedInTree(isWide: true),
        const SingleActivator(
          LogicalKeyboardKey.keyE,
          control: true,
          shift: true,
        ): () => _collapseAllTreeBranches(isWide: true),
        const SingleActivator(LogicalKeyboardKey.digit0, control: true):
            _resetCladeFocus,
        const SingleActivator(LogicalKeyboardKey.comma, control: true):
            _openSettingsDialog,
        const SingleActivator(LogicalKeyboardKey.digit1, control: true): () =>
            _treeFocusNode.requestFocus(),
        const SingleActivator(LogicalKeyboardKey.digit2, control: true): () =>
            _inspectorFocusNode.requestFocus(),
      });
    }

    return bindings;
  }

  void _invokeFocusedTextIntent(Intent intent) {
    final ctx = FocusManager.instance.primaryFocus?.context;
    if (ctx != null) {
      Actions.maybeInvoke(ctx, intent);
    }
  }

  List<PlatformMenuItem> _getOrBuildMacOsMenus() {
    final hasDb = _controller.hasDatabase;
    final isSyncing = _controller.isSyncing;
    final dbPath = _controller.status?.dbPath ?? '';
    final selectedNode = _controller.selectedDetails?.node;
    final hasSelection = selectedNode != null;
    final canFocusClade = selectedNode != null &&
        _controller.canExpandNode(selectedNode) &&
        selectedNode.taxId != _controller.focusRootTaxId;
    final canGoBack = _controller.canGoBack;
    final canGoForward = _controller.canGoForward;
    final hasMultipleExpanded = _controller.expandedIds.length > 1;
    final isCladeFocused = _controller.isCladeFocused;
    final isCurrentRoute = _isCurrentPrimaryRoute();
    final isTextFocused = _isEditableTextFocused();

    final signature = (
      hasDb,
      isSyncing,
      dbPath,
      selectedNode?.taxId,
      canFocusClade,
      canGoBack,
      canGoForward,
      hasMultipleExpanded,
      isCladeFocused,
      isCurrentRoute,
      isTextFocused,
    );
    if (_cachedMacOsMenus != null && _lastMacOsMenuSignature == signature) {
      return _cachedMacOsMenus!;
    }

    final menus = <PlatformMenuItem>[
      PlatformMenu(
        label: 'PhyloSurf',
        menus: [
          if (PlatformProvidedMenuItem.hasMenu(
            PlatformProvidedMenuItemType.about,
          ))
            const PlatformProvidedMenuItem(
              type: PlatformProvidedMenuItemType.about,
            ),
          PlatformMenuItemGroup(
            members: [
              PlatformMenuItem(
                label: 'Settings…',
                shortcut: const SingleActivator(
                  LogicalKeyboardKey.comma,
                  meta: true,
                ),
                onSelected:
                    hasDb && isCurrentRoute ? _openSettingsDialog : null,
              ),
              PlatformMenuItem(
                label: 'Check for Taxonomy Updates…',
                onSelected: hasDb && !isSyncing && isCurrentRoute
                    ? () => _runDbSync(force: false)
                    : null,
              ),
            ],
          ),
          if (PlatformProvidedMenuItem.hasMenu(
            PlatformProvidedMenuItemType.servicesSubmenu,
          ))
            const PlatformProvidedMenuItem(
              type: PlatformProvidedMenuItemType.servicesSubmenu,
            ),
          PlatformMenuItemGroup(
            members: [
              if (PlatformProvidedMenuItem.hasMenu(
                PlatformProvidedMenuItemType.hide,
              ))
                const PlatformProvidedMenuItem(
                  type: PlatformProvidedMenuItemType.hide,
                ),
              if (PlatformProvidedMenuItem.hasMenu(
                PlatformProvidedMenuItemType.hideOtherApplications,
              ))
                const PlatformProvidedMenuItem(
                  type: PlatformProvidedMenuItemType.hideOtherApplications,
                ),
              if (PlatformProvidedMenuItem.hasMenu(
                PlatformProvidedMenuItemType.showAllApplications,
              ))
                const PlatformProvidedMenuItem(
                  type: PlatformProvidedMenuItemType.showAllApplications,
                ),
            ],
          ),
          if (PlatformProvidedMenuItem.hasMenu(
            PlatformProvidedMenuItemType.quit,
          ))
            const PlatformProvidedMenuItem(
              type: PlatformProvidedMenuItemType.quit,
            ),
        ],
      ),
      PlatformMenu(
        label: 'File',
        menus: [
          if (dbPath.isNotEmpty)
            PlatformMenuItemGroup(
              members: [
                PlatformMenuItem(
                  label: 'Reveal Database in Finder…',
                  onSelected: hasDb
                      ? () => unawaited(
                            MacosPlatformBridge.revealInFinder(dbPath),
                          )
                      : null,
                ),
              ],
            ),
          PlatformMenuItem(
            label: 'Close Window',
            shortcut: const SingleActivator(
              LogicalKeyboardKey.keyW,
              meta: true,
            ),
            onSelected: _handleMacOsCloseWindow,
          ),
        ],
      ),
      PlatformMenu(
        label: 'Edit',
        menus: [
          PlatformMenuItemGroup(
            members: [
              PlatformMenuItem(
                label: 'Undo',
                shortcut: const SingleActivator(
                  LogicalKeyboardKey.keyZ,
                  meta: true,
                ),
                onSelected: isTextFocused
                    ? () => _invokeFocusedTextIntent(
                          const UndoTextIntent(SelectionChangedCause.keyboard),
                        )
                    : null,
              ),
              PlatformMenuItem(
                label: 'Redo',
                shortcut: const SingleActivator(
                  LogicalKeyboardKey.keyZ,
                  meta: true,
                  shift: true,
                ),
                onSelected: isTextFocused
                    ? () => _invokeFocusedTextIntent(
                          const RedoTextIntent(SelectionChangedCause.keyboard),
                        )
                    : null,
              ),
            ],
          ),
          PlatformMenuItemGroup(
            members: [
              PlatformMenuItem(
                label: 'Cut',
                shortcut: const SingleActivator(
                  LogicalKeyboardKey.keyX,
                  meta: true,
                ),
                onSelected: isTextFocused
                    ? () => _invokeFocusedTextIntent(
                          CopySelectionTextIntent.cut(
                            SelectionChangedCause.keyboard,
                          ),
                        )
                    : null,
              ),
              PlatformMenuItem(
                label: 'Copy',
                shortcut: const SingleActivator(
                  LogicalKeyboardKey.keyC,
                  meta: true,
                ),
                onSelected: isTextFocused
                    ? () => _invokeFocusedTextIntent(
                          CopySelectionTextIntent.copy,
                        )
                    : (hasSelection && isCurrentRoute
                        ? _copySelectedScientificName
                        : null),
              ),
              PlatformMenuItem(
                label: 'Paste',
                shortcut: const SingleActivator(
                  LogicalKeyboardKey.keyV,
                  meta: true,
                ),
                onSelected: isTextFocused
                    ? () => _invokeFocusedTextIntent(
                          const PasteTextIntent(SelectionChangedCause.keyboard),
                        )
                    : null,
              ),
              PlatformMenuItem(
                label: 'Select All',
                shortcut: const SingleActivator(
                  LogicalKeyboardKey.keyA,
                  meta: true,
                ),
                onSelected: isTextFocused
                    ? () => _invokeFocusedTextIntent(
                          const SelectAllTextIntent(
                            SelectionChangedCause.keyboard,
                          ),
                        )
                    : null,
              ),
            ],
          ),
          PlatformMenuItemGroup(
            members: [
              PlatformMenuItem(
                label: 'Copy Scientific Name',
                shortcut: const SingleActivator(
                  LogicalKeyboardKey.keyC,
                  meta: true,
                  shift: true,
                ),
                onSelected: hasSelection && isCurrentRoute
                    ? _copySelectedScientificName
                    : null,
              ),
              PlatformMenuItem(
                label: 'Copy TaxID',
                shortcut: const SingleActivator(
                  LogicalKeyboardKey.keyI,
                  meta: true,
                  shift: true,
                ),
                onSelected:
                    hasSelection && isCurrentRoute ? _copySelectedTaxId : null,
              ),
              PlatformMenuItem(
                label: 'Copy Full Lineage',
                shortcut: const SingleActivator(
                  LogicalKeyboardKey.keyL,
                  meta: true,
                  shift: true,
                ),
                onSelected: hasSelection && isCurrentRoute
                    ? _copySelectedLineage
                    : null,
              ),
              PlatformMenuItem(
                label: 'Copy Summary',
                onSelected: hasSelection && isCurrentRoute
                    ? _copySelectedSummary
                    : null,
              ),
            ],
          ),
          PlatformMenuItemGroup(
            members: [
              PlatformMenuItem(
                label: 'Find Taxon…',
                shortcut: const SingleActivator(
                  LogicalKeyboardKey.keyF,
                  meta: true,
                ),
                onSelected:
                    hasDb && isCurrentRoute ? _focusDesktopSearch : null,
              ),
              PlatformMenuItem(
                label: 'Quick Jump…',
                shortcut: const SingleActivator(
                  LogicalKeyboardKey.keyK,
                  meta: true,
                ),
                onSelected:
                    hasDb && isCurrentRoute ? _focusDesktopSearch : null,
              ),
            ],
          ),
        ],
      ),
      PlatformMenu(
        label: 'Navigate',
        menus: [
          PlatformMenuItemGroup(
            members: [
              PlatformMenuItem(
                label: 'Back',
                shortcut: const SingleActivator(
                  LogicalKeyboardKey.bracketLeft,
                  meta: true,
                ),
                onSelected: canGoBack && isCurrentRoute
                    ? () => _navigateHistoryBack(isWide: true)
                    : null,
              ),
              PlatformMenuItem(
                label: 'Forward',
                shortcut: const SingleActivator(
                  LogicalKeyboardKey.bracketRight,
                  meta: true,
                ),
                onSelected: canGoForward && isCurrentRoute
                    ? () => _navigateHistoryForward(isWide: true)
                    : null,
              ),
            ],
          ),
          PlatformMenuItemGroup(
            members: [
              PlatformMenuItem(
                label: 'Locate Selected in Tree',
                shortcut: const SingleActivator(
                  LogicalKeyboardKey.keyL,
                  meta: true,
                ),
                onSelected: hasSelection && isCurrentRoute
                    ? () => _locateSelectedInTree(isWide: true)
                    : null,
              ),
              PlatformMenuItem(
                label: 'Collapse All Branches',
                shortcut: const SingleActivator(
                  LogicalKeyboardKey.keyE,
                  meta: true,
                  shift: true,
                ),
                onSelected: hasMultipleExpanded && isCurrentRoute
                    ? () => _collapseAllTreeBranches(isWide: true)
                    : null,
              ),
              PlatformMenuItem(
                label: 'Focus Selected Clade',
                shortcut: const SingleActivator(
                  LogicalKeyboardKey.enter,
                  meta: true,
                ),
                onSelected:
                    canFocusClade && isCurrentRoute ? _focusSelectedClade : null,
              ),
              PlatformMenuItem(
                label: 'Reset Clade Focus',
                shortcut: const SingleActivator(
                  LogicalKeyboardKey.digit0,
                  meta: true,
                ),
                onSelected:
                    isCladeFocused && isCurrentRoute ? _resetCladeFocus : null,
              ),
            ],
          ),
          PlatformMenuItemGroup(
            members: [
              PlatformMenuItem(
                label: 'Toggle Bookmark',
                shortcut: const SingleActivator(
                  LogicalKeyboardKey.keyB,
                  meta: true,
                ),
                onSelected: hasSelection && isCurrentRoute
                    ? _toggleSelectedBookmark
                    : null,
              ),
              PlatformMenuItem(
                label: 'Bookmarks & Recently Viewed…',
                shortcut: const SingleActivator(
                  LogicalKeyboardKey.keyB,
                  meta: true,
                  shift: true,
                ),
                onSelected:
                    hasDb && isCurrentRoute ? _openBookmarksDialog : null,
              ),
              PlatformMenuItem(
                label: 'Pronounce Scientific Name',
                shortcut: const SingleActivator(
                  LogicalKeyboardKey.keyP,
                  meta: true,
                  shift: true,
                ),
                onSelected:
                    hasSelection && isCurrentRoute ? _pronounceSelected : null,
              ),
            ],
          ),
        ],
      ),
      PlatformMenu(
        label: 'View',
        menus: [
          PlatformMenuItemGroup(
            members: [
              PlatformMenuItem(
                label: 'Focus Taxonomic Tree',
                shortcut: const SingleActivator(
                  LogicalKeyboardKey.digit1,
                  meta: true,
                ),
                onSelected: hasDb && isCurrentRoute
                    ? () => _treeFocusNode.requestFocus()
                    : null,
              ),
              PlatformMenuItem(
                label: 'Focus Taxon Inspector',
                shortcut: const SingleActivator(
                  LogicalKeyboardKey.digit2,
                  meta: true,
                ),
                onSelected: hasDb && isCurrentRoute
                    ? () => _inspectorFocusNode.requestFocus()
                    : null,
              ),
            ],
          ),
          if (PlatformProvidedMenuItem.hasMenu(
            PlatformProvidedMenuItemType.toggleFullScreen,
          ))
            const PlatformMenuItemGroup(
              members: [
                PlatformProvidedMenuItem(
                  type: PlatformProvidedMenuItemType.toggleFullScreen,
                ),
              ],
            ),
        ],
      ),
      PlatformMenu(
        label: 'Window',
        menus: [
          PlatformMenuItemGroup(
            members: [
              if (PlatformProvidedMenuItem.hasMenu(
                PlatformProvidedMenuItemType.minimizeWindow,
              ))
                const PlatformProvidedMenuItem(
                  type: PlatformProvidedMenuItemType.minimizeWindow,
                ),
              if (PlatformProvidedMenuItem.hasMenu(
                PlatformProvidedMenuItemType.zoomWindow,
              ))
                const PlatformProvidedMenuItem(
                  type: PlatformProvidedMenuItemType.zoomWindow,
                ),
            ],
          ),
          if (PlatformProvidedMenuItem.hasMenu(
            PlatformProvidedMenuItemType.arrangeWindowsInFront,
          ))
            const PlatformMenuItemGroup(
              members: [
                PlatformProvidedMenuItem(
                  type: PlatformProvidedMenuItemType.arrangeWindowsInFront,
                ),
              ],
            ),
        ],
      ),
      PlatformMenu(
        label: 'Help',
        menus: [
          PlatformMenuItem(
            label: 'NCBI Taxonomy Website',
            onSelected: () => unawaited(
              openExternalUri(
                Uri.parse('https://www.ncbi.nlm.nih.gov/taxonomy'),
                launcher: widget.uriLauncher,
              ),
            ),
          ),
          PlatformMenuItem(
            label: 'PhyloSurf on GitHub',
            onSelected: () => unawaited(
              openExternalUri(
                Uri.parse('https://github.com/erikkr93/phylosurf'),
                launcher: widget.uriLauncher,
              ),
            ),
          ),
        ],
      ),
    ];

    _lastMacOsMenuSignature = signature;
    _cachedMacOsMenus = menus;
    return menus;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final size = MediaQuery.sizeOf(context);
    final isWide = _isWideViewport(size);
    final isLight = theme.brightness == Brightness.light;
    final isMac = isMacOSPlatform;
    final status = _controller.status;

    final canSystemPop = isWide ||
        !_controller.hasDatabase ||
        (_mobileTabIndex == 0 &&
            _controller.query.trim().isEmpty &&
            !_controller.canGoBack);

    final overlayStyle = SystemUiOverlayStyle(
      statusBarColor: Colors.transparent,
      systemNavigationBarColor: Colors.transparent,
      systemNavigationBarDividerColor: Colors.transparent,
      statusBarIconBrightness: isLight ? Brightness.dark : Brightness.light,
      statusBarBrightness: isLight ? Brightness.light : Brightness.dark,
      systemNavigationBarIconBrightness:
          isLight ? Brightness.dark : Brightness.light,
    );

    Widget content = AnnotatedRegion<SystemUiOverlayStyle>(
      value: overlayStyle,
      child: Listener(
        behavior: HitTestBehavior.translucent,
        onPointerDown: (e) => _handleGlobalPointerDown(e, isWide: isWide),
        child: CallbackShortcuts(
          bindings: _buildGlobalShortcuts(isWide: isWide, isMac: isMac),
          child: Focus(
            skipTraversal: true,
            canRequestFocus: false,
            onKeyEvent: (_, event) => _handleGlobalFallbackKeyEvent(
              event,
              isWide: isWide,
              isMac: isMac,
            ),
            child: PopScope(
              canPop: canSystemPop,
              onPopInvokedWithResult: (didPop, _) {
                if (didPop) return;
                _handleCompactSystemBack();
              },
              child: Scaffold(
                appBar: _buildAppBar(
                  theme,
                  isWide: isWide,
                  isMac: isMac,
                  status: status,
                ),
                body: _buildBody(theme, isWide: isWide),
                bottomNavigationBar: !isWide && _controller.hasDatabase
                    ? NavigationBar(
                        selectedIndex: _mobileTabIndex,
                        onDestinationSelected: (i) {
                          if (i != _mobileTabIndex) {
                            FocusManager.instance.primaryFocus?.unfocus();
                            setState(() => _mobileTabIndex = i);
                          }
                        },
                        destinations: const [
                          NavigationDestination(
                            icon: Icon(Icons.account_tree_outlined),
                            selectedIcon: Icon(Icons.account_tree),
                            label: 'Tree',
                          ),
                          NavigationDestination(
                            icon: Icon(Icons.search),
                            label: 'Search',
                          ),
                        ],
                      )
                    : null,
              ),
            ),
          ),
        ),
      ),
    );

    if (isMac) {
      content = PlatformMenuBar(
        menus: _getOrBuildMacOsMenus(),
        child: content,
      );
    }

    return content;
  }

  void _handleCompactSystemBack() {
    if (_mobileTabIndex == 1) {
      if (_controller.query.trim().isNotEmpty) {
        _searchController.clear();
        _controller.setQuery('');
      } else {
        FocusManager.instance.primaryFocus?.unfocus();
        setState(() => _mobileTabIndex = 0);
      }
      return;
    }

    if (_controller.canGoBack) {
      final taxId = _controller.goBack();
      if (taxId != null) {
        _scrollTreeToTaxon(taxId);
      }
    }
  }

  PreferredSizeWidget _buildAppBar(
    ThemeData theme, {
    required bool isWide,
    required bool isMac,
    required DatabaseStatus? status,
  }) {
    final filterCount = _activeFilterCount;

    if (isWide) {
      final prevNode = _controller.previousHistoryNode;
      final nextNode = _controller.nextHistoryNode;
      final backShortcut = isMac ? '⌘[' : 'Alt+←';
      final fwdShortcut = isMac ? '⌘]' : 'Alt+→';
      final bookmarksShortcut = formatPlatformShortcut(
        'B',
        primary: true,
        shift: true,
        isMacOverride: isMac,
      );
      final settingsShortcut = formatPlatformShortcut(
        ',',
        primary: true,
        isMacOverride: isMac,
      );
      final bookmarksCount = _controller.bookmarks.length;

      return AppBar(
        toolbarHeight: isMac ? 48 : null,
        scrolledUnderElevation: 0,
        bottom: isMac
            ? PreferredSize(
                preferredSize: const Size.fromHeight(1),
                child: Divider(
                  height: 1,
                  color: theme.colorScheme.outlineVariant,
                ),
              )
            : null,
        title: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (_controller.hasDatabase) ...[
              IconButton(
                tooltip: prevNode != null
                    ? 'Back to ${prevNode.scientificName} ($backShortcut)'
                    : 'Back ($backShortcut)',
                icon: const Icon(Icons.arrow_back),
                onPressed: _controller.canGoBack
                    ? () => _navigateHistoryBack(isWide: true)
                    : null,
              ),
              IconButton(
                tooltip: nextNode != null
                    ? 'Forward to ${nextNode.scientificName} ($fwdShortcut)'
                    : 'Forward ($fwdShortcut)',
                icon: const Icon(Icons.arrow_forward),
                onPressed: _controller.canGoForward
                    ? () => _navigateHistoryForward(isWide: true)
                    : null,
              ),
              const SizedBox(width: 6),
            ],
            ClipRRect(
              borderRadius: BorderRadius.circular(6),
              child: Image.asset(
                'assets/icon/phylosurf_icon.png',
                width: isMac ? 24 : 28,
                height: isMac ? 24 : 28,
              ),
            ),
            const SizedBox(width: 10),
            const Flexible(
              child: Text('PhyloSurf', overflow: TextOverflow.ellipsis),
            ),
            if (_controller.hasDatabase && status != null) ...[
              const SizedBox(width: 10),
              Tooltip(
                message:
                    '${status.nodeCount} taxa · ${status.nameCount} names · '
                    '${status.compactImport ? "Compact" : "Full"} DB\n'
                    'Click for ${isMac ? "Settings" : "Database & Voice Settings"} ($settingsShortcut)',
                child: ActionChip(
                  label: Text('${_formatCount(status.nodeCount)} taxa'),
                  visualDensity: VisualDensity.compact,
                  onPressed: _openSettingsDialog,
                ),
              ),
            ],
          ],
        ),
        actions: [
          if (_controller.hasDatabase) ...[
            IconButton(
              key: const ValueKey('desktop_appbar_bookmarks_button'),
              tooltip: 'Bookmarks & Recently Viewed ($bookmarksShortcut)',
              onPressed: _openBookmarksDialog,
              icon: Badge(
                isLabelVisible: bookmarksCount > 0,
                label: Text('$bookmarksCount'),
                child: const Icon(Icons.bookmarks_outlined),
              ),
            ),
            IconButton(
              key: const ValueKey('desktop_appbar_settings_button'),
              tooltip: isMac
                  ? 'Settings ($settingsShortcut)'
                  : 'Database & Voice Settings ($settingsShortcut)',
              icon: const Icon(Icons.settings_outlined),
              onPressed: _openSettingsDialog,
            ),
            Padding(
              padding: const EdgeInsets.only(right: 12),
              child: Tooltip(
                message: 'Check NCBI for taxonomy updates',
                child: FilledButton.tonalIcon(
                  onPressed: _controller.isSyncing
                      ? null
                      : () => _runDbSync(force: false),
                  icon: _controller.isSyncing
                      ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.cloud_download_outlined, size: 18),
                  label:
                      Text(_controller.isSyncing ? 'Updating...' : 'Update DB'),
                ),
              ),
            ),
          ],
        ],
      );
    }

    return AppBar(
      titleSpacing: 12,
      title: Row(
        children: [
          ClipRRect(
            borderRadius: BorderRadius.circular(6),
            child: Image.asset(
              'assets/icon/phylosurf_icon.png',
              width: 26,
              height: 26,
            ),
          ),
          const SizedBox(width: 10),
          Flexible(
            child: Text(
              'PhyloSurf',
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.titleLarge?.copyWith(
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ],
      ),
      actions: [
        if (_controller.hasDatabase) ...[
          IconButton(
            key: const ValueKey('mobile_appbar_filter_button'),
            tooltip: 'Filters',
            onPressed: () => showFilterSheet(
              context: context,
              controller: _controller,
            ),
            icon: Badge(
              isLabelVisible: filterCount > 0,
              label: Text('$filterCount'),
              child: const Icon(Icons.filter_list_rounded),
            ),
          ),
          PopupMenuButton<String>(
            key: const ValueKey('mobile_appbar_menu_button'),
            tooltip: 'More options',
            onSelected: (value) {
              if (value == 'update') {
                _runDbSync(force: false);
              } else if (value == 'settings') {
                showDatabaseAndVoiceSheet(
                  context: context,
                  controller: _controller,
                  speechService: _speechService,
                  onRunDbSync: _runDbSync,
                  isDesktop: false,
                );
              }
            },
            itemBuilder: (context) => [
              PopupMenuItem<String>(
                value: 'update',
                enabled: !_controller.isSyncing,
                child: ListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  leading: _controller.isSyncing
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.cloud_download_outlined),
                  title: Text(
                    _controller.isSyncing
                        ? 'Updating database...'
                        : 'Check for DB updates',
                  ),
                ),
              ),
              PopupMenuItem<String>(
                value: 'settings',
                child: ListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(Icons.settings_outlined),
                  title: const Text('Database & Voice'),
                  subtitle: status != null
                      ? Text('${_formatCount(status.nodeCount)} taxa indexed')
                      : null,
                ),
              ),
            ],
          ),
        ],
      ],
    );
  }

  Widget _buildBody(ThemeData theme, {required bool isWide}) {
    if (_controller.isInitializing) {
      return const Center(child: CircularProgressIndicator());
    }

    if (!_controller.hasDatabase) {
      return _buildOnboardingView(theme, isCompact: !isWide);
    }

    if (isWide) {
      return LayoutBuilder(
        builder: (context, constraints) {
          final maxTreeWidth =
              math.max(260.0, math.min(900.0, constraints.maxWidth - 380.0));
          final defaultTreeWidth =
              (constraints.maxWidth * 0.36).clamp(300.0, 420.0);
          final treeWidth = (_liveTreePaneWidth ??
                  _controller.desktopTreePaneWidth ??
                  defaultTreeWidth)
              .clamp(240.0, maxTreeWidth);

          return Column(
            children: [
              if (_controller.isSyncing || _controller.syncError != null)
                _buildSyncBanner(theme),
              _buildDesktopSearchHeader(theme),
              const Divider(height: 1),
              Expanded(
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    SizedBox(
                      width: treeWidth,
                      child: _buildTreePane(theme, isCompact: false),
                    ),
                    _buildResizableSplitDivider(
                      theme,
                      currentWidth: treeWidth,
                      minWidth: 240.0,
                      maxWidth: maxTreeWidth,
                    ),
                    Expanded(
                      child: Column(
                        children: [
                          AnimatedContainer(
                            duration: const Duration(milliseconds: 120),
                            height: 2,
                            color: _inspectorFocusNode.hasFocus
                                ? theme.colorScheme.primary
                                : Colors.transparent,
                          ),
                          Expanded(
                            child: TaxonInspectorView(
                              controller: _controller,
                              speechService: _speechService,
                              scrollController: _inspectorScrollController,
                              focusNode: _inspectorFocusNode,
                              isCompact: false,
                              isSheet: false,
                              onSelectTaxon: (taxId) => _revealAndScroll(
                                taxId,
                                clearSearch: false,
                                focusTree: false,
                              ),
                              onSecondaryTapTaxon: (ctx, node, pos) =>
                                  _openDesktopContextMenu(
                                ctx,
                                node,
                                pos,
                                includeLocateInTree: true,
                              ),
                              onToggleSpeak: _toggleSpeakTaxon,
                              onSearchGoogle: _searchGoogleName,
                              onAskGemini: _askGeminiForTaxon,
                              onOpenNcbiTaxonomy: _openNcbiTaxonomy,
                              onShareTaxon: _shareTaxon,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ],
          );
        },
      );
    }

    return Column(
      children: [
        if (_controller.isSyncing || _controller.syncError != null)
          _buildSyncBanner(theme),
        Expanded(
          child: IndexedStack(
            index: _mobileTabIndex,
            children: [
              _buildMobileTreeTab(theme),
              _buildMobileSearchTab(theme),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildResizableSplitDivider(
    ThemeData theme, {
    required double currentWidth,
    required double minWidth,
    required double maxWidth,
  }) {
    final isActive = _isResizingDivider || _isHoveringDivider;
    return MouseRegion(
      cursor: SystemMouseCursors.resizeColumn,
      onEnter: (_) => setState(() => _isHoveringDivider = true),
      onExit: (_) => setState(() => _isHoveringDivider = false),
      child: Tooltip(
        message: 'Drag to resize · Double-click to reset',
        waitDuration: const Duration(milliseconds: 700),
        child: GestureDetector(
          key: const ValueKey('desktop_split_pane_divider'),
          behavior: HitTestBehavior.translucent,
          onHorizontalDragStart: (_) {
            setState(() {
              _isResizingDivider = true;
              _liveTreePaneWidth = currentWidth;
            });
          },
          onHorizontalDragUpdate: (details) {
            final next = ((_liveTreePaneWidth ?? currentWidth) +
                    details.delta.dx)
                .clamp(minWidth, maxWidth);
            setState(() => _liveTreePaneWidth = next);
          },
          onHorizontalDragEnd: (_) {
            final finalWidth = _liveTreePaneWidth;
            setState(() => _isResizingDivider = false);
            if (finalWidth != null) {
              _controller.setDesktopTreePaneWidth(finalWidth);
            }
          },
          onHorizontalDragCancel: () {
            setState(() {
              _isResizingDivider = false;
              _liveTreePaneWidth = null;
            });
          },
          onDoubleTap: () {
            setState(() => _liveTreePaneWidth = null);
            _controller.setDesktopTreePaneWidth(null);
          },
          child: SizedBox(
            width: 8,
            child: Center(
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 120),
                width: isActive ? 3 : 1,
                color: isActive
                    ? theme.colorScheme.primary
                    : theme.colorScheme.outlineVariant,
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildMobileTreeTab(ThemeData theme) {
    final selected = _controller.selectedDetails?.node;
    final commonName = _controller.selectedDetails != null
        ? findPrimaryCommonName(_controller.selectedDetails!.names)
        : null;

    return Column(
      children: [
        Expanded(child: _buildTreePane(theme, isCompact: true)),
        if (selected != null)
          _buildSelectedTaxonMiniBar(
            theme,
            selected: selected,
            commonName: commonName,
          ),
      ],
    );
  }

  Widget _buildSelectedTaxonMiniBar(
    ThemeData theme, {
    required TaxonNode selected,
    required String? commonName,
  }) {
    final subtitleParts = <String>[
      ?commonName,
      if (selected.rank != 'no rank') selected.rank,
      'TaxID: ${selected.taxId}',
    ];

    return GestureDetector(
      key: const ValueKey('mobile_selected_mini_bar'),
      onVerticalDragEnd: (details) {
        final velocity = details.primaryVelocity ?? 0;
        if (velocity < -150) {
          _openInspectorSheet();
        }
      },
      child: Material(
        color: theme.colorScheme.surfaceContainerHigh,
        elevation: 2,
        child: InkWell(
          onTap: _openInspectorSheet,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Divider(height: 1),
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Container(
                  width: 32,
                  height: 3.5,
                  decoration: BoxDecoration(
                    color: theme.colorScheme.onSurfaceVariant
                        .withValues(alpha: 0.4),
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 4, 8, 8),
                child: Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            selected.scientificName,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.titleSmall?.copyWith(
                              fontWeight: FontWeight.w600,
                              fontStyle:
                                  isItalicizedBiologicalRank(selected.rank)
                                      ? FontStyle.italic
                                      : FontStyle.normal,
                            ),
                          ),
                          const SizedBox(height: 1),
                          Text(
                            subtitleParts.join(' • '),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: theme.colorScheme.onSurfaceVariant,
                            ),
                          ),
                        ],
                      ),
                    ),
                    ListenableBuilder(
                      listenable: _speechService,
                      builder: (context, _) {
                        final isActiveForThis =
                            _speechService.activeScientificName ==
                                selected.scientificName;
                        final isPreparingThis =
                            isActiveForThis && _speechService.isPreparing;
                        final isSpeakingThis =
                            isActiveForThis && _speechService.isSpeaking;
                        return IconButton(
                          tooltip: isPreparingThis
                              ? 'Cancel voice download'
                              : isSpeakingThis
                                  ? 'Stop pronunciation'
                                  : 'Pronounce scientific name',
                          icon: isPreparingThis
                              ? SizedBox(
                                  width: 20,
                                  height: 20,
                                  child: CircularProgressIndicator(
                                    value: _speechService.preparationProgress,
                                    strokeWidth: 2,
                                  ),
                                )
                              : Icon(
                                  isSpeakingThis
                                      ? Icons.stop_circle_outlined
                                      : Icons.volume_up_outlined,
                                  color: isSpeakingThis
                                      ? theme.colorScheme.primary
                                      : theme.colorScheme.onSurface,
                                ),
                          onPressed: () => _toggleSpeakTaxon(
                            context,
                            selected.scientificName,
                          ),
                        );
                      },
                    ),
                    IconButton(
                      key: const ValueKey('mobile_mini_bar_inspect_button'),
                      tooltip: 'Inspect',
                      icon: const Icon(Icons.keyboard_arrow_up_rounded),
                      onPressed: _openInspectorSheet,
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildMobileSearchTab(ThemeData theme) {
    final hasQuery = _controller.query.trim().isNotEmpty;
    final filterCount = _activeFilterCount;

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 10, 12, 8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              TextField(
                key: const ValueKey('mobile_search_field'),
                controller: _searchController,
                textInputAction: TextInputAction.search,
                onChanged: _controller.setQuery,
                onSubmitted: (_) =>
                    FocusManager.instance.primaryFocus?.unfocus(),
                decoration: InputDecoration(
                  hintText: 'Search scientific or common name...',
                  prefixIcon: const Icon(Icons.search),
                  suffixIcon: _controller.query.isNotEmpty
                      ? IconButton(
                          tooltip: 'Clear search',
                          icon: const Icon(Icons.close),
                          onPressed: () {
                            _searchController.clear();
                            _controller.setQuery('');
                          },
                        )
                      : null,
                  isDense: true,
                  border: const OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 8),
              SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(
                  children: [
                    for (final scope in const [
                      (NameFilter.all, 'All'),
                      (NameFilter.scientific, 'Scientific'),
                      (NameFilter.common, 'Common'),
                    ]) ...[
                      ChoiceChip(
                        label: Text(scope.$2),
                        selected: _controller.filter == scope.$1,
                        visualDensity: VisualDensity.compact,
                        materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        onSelected: (_) => _controller.setFilter(scope.$1),
                      ),
                      const SizedBox(width: 6),
                    ],
                    ActionChip(
                      avatar: const Icon(Icons.tune, size: 16),
                      label: Text(
                        filterCount > 0 ? 'Filters ($filterCount)' : 'Filters',
                      ),
                      visualDensity: VisualDensity.compact,
                      materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      onPressed: () => showFilterSheet(
                        context: context,
                        controller: _controller,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
        if (_controller.isSearching)
          const LinearProgressIndicator(minHeight: 2)
        else
          const Divider(height: 1),
        Expanded(
          child: hasQuery
              ? _buildMobileSearchResultsList(theme)
              : _buildMobileSearchEmptyState(theme),
        ),
      ],
    );
  }

  Widget _buildMobileSearchEmptyState(ThemeData theme) {
    final bookmarks = _controller.bookmarks;
    final recents = _controller.recents;

    return ListView(
      key: const PageStorageKey<String>('mobile_search_empty_list'),
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
      children: [
        if (bookmarks.isNotEmpty) ...[
          Text(
            'Bookmarks',
            style: theme.textTheme.titleSmall?.copyWith(
              color: theme.colorScheme.primary,
            ),
          ),
          const SizedBox(height: 6),
          Card(
            margin: EdgeInsets.zero,
            color: theme.colorScheme.surfaceContainerLow,
            child: Column(
              children: [
                for (int i = 0; i < bookmarks.length; i++) ...[
                  if (i > 0) const Divider(height: 1),
                  _buildSavedTaxonTile(
                    theme,
                    bookmarks[i],
                    isBookmarkSection: true,
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(height: 18),
        ],
        if (recents.isNotEmpty) ...[
          Row(
            children: [
              Text(
                'Recently Viewed',
                style: theme.textTheme.titleSmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
              const Spacer(),
              TextButton(
                style: TextButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                ),
                onPressed: _controller.clearRecents,
                child: const Text('Clear'),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Card(
            margin: EdgeInsets.zero,
            color: theme.colorScheme.surfaceContainerLow,
            child: Column(
              children: [
                for (int i = 0; i < recents.length; i++) ...[
                  if (i > 0) const Divider(height: 1),
                  _buildSavedTaxonTile(
                    theme,
                    recents[i],
                    isBookmarkSection: false,
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(height: 18),
        ],
        Text(
          'Try Searching',
          style: theme.textTheme.titleSmall?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final example in _kStarterSearchExamples)
              ActionChip(
                avatar: const Icon(Icons.search, size: 16),
                label: Text(
                  example,
                  style: const TextStyle(fontStyle: FontStyle.italic),
                ),
                onPressed: () {
                  _searchController.text = example;
                  _controller.setQuery(example);
                },
              ),
          ],
        ),
      ],
    );
  }

  Widget _buildSavedTaxonTile(
    ThemeData theme,
    SavedTaxon saved, {
    required bool isBookmarkSection,
  }) {
    final subtitleParts = <String>[
      ?saved.commonName,
      if (saved.rank != 'no rank') saved.rank,
      'TaxID: ${saved.taxId}',
    ];
    return ListTile(
      dense: true,
      leading: Icon(
        isBookmarkSection ? Icons.bookmark : Icons.history,
        size: 20,
        color: isBookmarkSection
            ? theme.colorScheme.primary
            : theme.colorScheme.onSurfaceVariant,
      ),
      title: Text(
        saved.scientificName,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          fontWeight: FontWeight.w600,
          fontStyle: isItalicizedBiologicalRank(saved.rank)
              ? FontStyle.italic
              : FontStyle.normal,
        ),
      ),
      subtitle: Text(
        subtitleParts.join(' • '),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
      trailing: IconButton(
        tooltip: 'Locate in tree',
        icon: const Icon(Icons.account_tree_outlined, size: 20),
        onPressed: () => _locateTaxonInTreeFromMobile(saved.taxId),
      ),
      onTap: () => _inspectTaxonFromMobileSearch(saved.taxId),
    );
  }

  Widget _buildMobileSearchResultsList(ThemeData theme) {
    final results = _controller.searchResults;
    if (results.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Text(
            _controller.isSearching
                ? 'Searching...'
                : 'No matching taxa found.',
            style: theme.textTheme.bodyMedium?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ),
      );
    }

    return ListView.separated(
      key: const PageStorageKey<String>('mobile_search_results_list'),
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      itemCount: results.length,
      separatorBuilder: (_, _) => const Divider(height: 1),
      itemBuilder: (context, index) {
        final r = results[index];
        final isMatchedScientific = r.matchedName == r.scientificName;
        final node = TaxonNode(
          taxId: r.taxId,
          parentTaxId: 1,
          rank: r.rank,
          scientificName: r.scientificName,
          childCount: 0,
        );
        return ListTile(
          contentPadding: const EdgeInsets.fromLTRB(16, 4, 4, 4),
          title: Text(
            r.matchedName,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontWeight: FontWeight.w600,
              fontStyle: isMatchedScientific &&
                      isItalicizedBiologicalRank(r.rank)
                  ? FontStyle.italic
                  : FontStyle.normal,
            ),
          ),
          subtitle: Text(
            [
              if (!isMatchedScientific) r.scientificName,
              r.rank,
              'TaxID: ${r.taxId}',
              if (!isMatchedScientific) r.nameClass,
            ].join(' • '),
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
          ),
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              IconButton(
                tooltip: 'Locate in tree',
                icon: const Icon(Icons.account_tree_outlined, size: 20),
                onPressed: () => _locateTaxonInTreeFromMobile(r.taxId),
              ),
              IconButton(
                tooltip: 'More actions',
                icon: const Icon(Icons.more_vert, size: 20),
                onPressed: () => _openQuickActions(
                  node,
                  includeLocateInTree: true,
                ),
              ),
            ],
          ),
          onTap: () => _inspectTaxonFromMobileSearch(r.taxId),
          onLongPress: () => _openQuickActions(
            node,
            includeLocateInTree: true,
          ),
        );
      },
    );
  }

  void _inspectTaxonFromMobileSearch(int taxId) {
    FocusManager.instance.primaryFocus?.unfocus();
    _controller.revealTaxon(taxId, clearSearch: false);
    _openInspectorSheet();
  }

  void _locateTaxonInTreeFromMobile(int taxId) {
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() => _mobileTabIndex = 0);
    _controller.revealTaxon(taxId, clearSearch: false);
    _scrollTreeToTaxon(taxId);
  }

  void _openInspectorSheet() {
    showTaxonInspectorSheet(
      context: context,
      controller: _controller,
      speechService: _speechService,
      onToggleSpeak: _toggleSpeakTaxon,
      onSearchGoogle: _searchGoogleName,
      onAskGemini: _askGeminiForTaxon,
      onOpenNcbiTaxonomy: _openNcbiTaxonomy,
      onShareTaxon: _shareTaxon,
      onLocateInTree: _locateTaxonInTreeFromMobile,
    );
  }

  void _openQuickActions(TaxonNode taxon, {bool includeLocateInTree = false}) {
    HapticFeedback.selectionClick();
    showTaxonQuickActionsSheet(
      context: context,
      taxon: taxon,
      isBookmarked: _controller.isBookmarked(taxon.taxId),
      onInspect: () {
        _controller.revealTaxon(taxon.taxId, clearSearch: false);
        if (!_isWideViewport(MediaQuery.sizeOf(context))) {
          _openInspectorSheet();
        }
      },
      onPronounce: () => _toggleSpeakTaxon(context, taxon.scientificName),
      onToggleBookmark: () => _controller.toggleBookmark(taxon),
      onSearchGoogle: () => _searchGoogleName(context, taxon.scientificName),
      onAskGemini: () => _askGeminiForTaxon(context, taxon),
      onOpenNcbiTaxonomy: () => _openNcbiTaxonomy(context, taxon.taxId),
      onLocateInTree: includeLocateInTree
          ? () => _locateTaxonInTreeFromMobile(taxon.taxId)
          : null,
    );
  }

  void _openDesktopContextMenu(
    BuildContext menuContext,
    TaxonNode taxon,
    Offset globalPosition, {
    bool includeTreeActions = false,
    bool includeLocateInTree = false,
  }) {
    final canExpand = _controller.canExpandNode(taxon);
    final isExpanded = _controller.expandedIds.contains(taxon.taxId);
    final details = _controller.selectedDetails;
    final lineageText = (details != null && details.node.taxId == taxon.taxId)
        ? formatLineageText(details.lineage)
        : null;

    showTaxonDesktopContextMenu(
      context: menuContext,
      globalPosition: globalPosition,
      taxon: taxon,
      isBookmarked: _controller.isBookmarked(taxon.taxId),
      lineageText: lineageText,
      onFocusClade: (includeTreeActions && canExpand && taxon.taxId != _controller.focusRootTaxId)
          ? () {
              _controller.focusClade(taxon.taxId);
              if (_treeHorizontalScrollController.hasClients) {
                _treeHorizontalScrollController.jumpTo(0);
              }
              _treeFocusNode.requestFocus();
            }
          : null,
      onCollapseSubtree: (includeTreeActions && isExpanded)
          ? () {
              _controller.collapseSubtree(taxon.taxId);
              _treeFocusNode.requestFocus();
            }
          : null,
      onCollapseSiblings: includeTreeActions
          ? () {
              _controller.collapseSiblingsOf(taxon.taxId);
              _scrollTreeToTaxon(taxon.taxId);
              _treeFocusNode.requestFocus();
            }
          : null,
      onLocateInTree: includeLocateInTree
          ? () {
              if (_searchPortalController.isShowing) {
                _searchPortalController.hide();
              }
              _revealAndScroll(taxon.taxId, clearSearch: false);
            }
          : null,
      onPronounce: () => _toggleSpeakTaxon(context, taxon.scientificName),
      onToggleBookmark: () => _controller.toggleBookmark(taxon),
      onSearchGoogle: () => _searchGoogleName(context, taxon.scientificName),
      onAskGemini: () => _askGeminiForTaxon(context, taxon),
      onOpenNcbiTaxonomy: () => _openNcbiTaxonomy(context, taxon.taxId),
    );
  }

  Future<void> _runDbSync({bool force = false, bool? compactImport}) async {
    final result = await _controller.syncFromNcbi(
      force: force,
      compactImport: compactImport,
    );
    if (!mounted) return;
    if (result.outcome == SyncOutcome.upToDate && result.message != null) {
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text(result.message!)));
    } else if (result.outcome == SyncOutcome.updated &&
        result.message != null) {
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text(result.message!)));
    }
  }

  Widget _buildOnboardingView(ThemeData theme, {required bool isCompact}) {
    final progress = _controller.syncProgress;
    final percentText = progress?.fraction != null
        ? ' (${(progress!.fraction!.clamp(0.0, 1.0) * 100).round()}%)'
        : '';

    return SafeArea(
      child: Center(
        child: SingleChildScrollView(
          padding: EdgeInsets.all(isCompact ? 16 : 24),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 480),
            child: Card(
              margin: EdgeInsets.zero,
              child: Padding(
                padding: EdgeInsets.all(isCompact ? 20 : 28),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Icon(
                          Icons.biotech_rounded,
                          size: 32,
                          color: theme.colorScheme.primary,
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Text(
                            'Download NCBI Taxonomy',
                            style: theme.textTheme.headlineSmall,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    Text(
                      'No local taxonomy database was found. Download '
                      'new_taxdump.tar.gz directly from NCBI and build an '
                      'offline SQLite FTS5 index for instant fuzzy search and '
                      'tree browsing.',
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                    const SizedBox(height: 10),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 8,
                      ),
                      decoration: BoxDecoration(
                        color: theme.colorScheme.surfaceContainerHighest
                            .withValues(alpha: 0.6),
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Row(
                        children: [
                          Icon(
                            isCompact
                                ? Icons.wifi_rounded
                                : Icons.storage_rounded,
                            size: 18,
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              isCompact
                                  ? (_compactImport
                                      ? '~70 MB download · ~150 MB storage (compact) · Wi-Fi recommended'
                                      : '~70 MB download · ~450 MB storage (full) · Wi-Fi recommended')
                                  : (_compactImport
                                      ? '~70 MB download · ~150 MB local disk space (compact)'
                                      : '~70 MB download · ~450 MB local disk space (full)'),
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: theme.colorScheme.onSurfaceVariant,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 18),
                    if (_controller.isSyncing && progress != null) ...[
                      LinearProgressIndicator(value: progress.fraction),
                      const SizedBox(height: 10),
                      Text(
                        '${progress.message}$percentText',
                        style: theme.textTheme.bodySmall,
                      ),
                    ] else ...[
                      if (_controller.syncError != null) ...[
                        Container(
                          width: double.infinity,
                          padding: const EdgeInsets.all(10),
                          decoration: BoxDecoration(
                            color: theme.colorScheme.errorContainer,
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: Text(
                            _controller.syncError!,
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: theme.colorScheme.onErrorContainer,
                            ),
                          ),
                        ),
                        const SizedBox(height: 12),
                      ],
                      CheckboxListTile(
                        contentPadding: EdgeInsets.zero,
                        controlAffinity: isCompact
                            ? ListTileControlAffinity.trailing
                            : ListTileControlAffinity.leading,
                        value: _compactImport,
                        onChanged: (v) =>
                            setState(() => _compactImport = v ?? false),
                        title: const Text(
                          'Compact import (recommended for mobile)',
                        ),
                        subtitle: const Text(
                          'Skip non-specific leaf taxa (sp., uncultured, environmental samples) for smaller DB & faster indexing.',
                        ),
                      ),
                      const SizedBox(height: 12),
                      SizedBox(
                        width: double.infinity,
                        child: FilledButton.icon(
                          onPressed: () => _runDbSync(
                            force: true,
                            compactImport: _compactImport,
                          ),
                          icon: const Icon(Icons.cloud_download_outlined),
                          label: const Text('Download & Build Database'),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildSyncBanner(ThemeData theme) {
    final progress = _controller.syncProgress;
    final err = _controller.syncError;
    final isError = err != null;
    final bgColor = isError
        ? theme.colorScheme.errorContainer
        : theme.colorScheme.secondaryContainer;
    final fgColor = isError
        ? theme.colorScheme.onErrorContainer
        : theme.colorScheme.onSecondaryContainer;
    final percentText = (!isError && progress?.fraction != null)
        ? ' (${(progress!.fraction!.clamp(0.0, 1.0) * 100).round()}%)'
        : '';

    return Material(
      color: bgColor,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    isError
                        ? err
                        : '${progress?.message ?? "Updating..."}$percentText',
                    maxLines: 3,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodySmall?.copyWith(color: fgColor),
                  ),
                  if (!isError && progress != null) ...[
                    const SizedBox(height: 4),
                    LinearProgressIndicator(value: progress.fraction),
                  ],
                ],
              ),
            ),
            if (isError) ...[
              const SizedBox(width: 8),
              TextButton(
                onPressed: () => _runDbSync(force: false),
                style: TextButton.styleFrom(
                  foregroundColor: fgColor,
                  visualDensity: VisualDensity.compact,
                ),
                child: const Text('Retry'),
              ),
              IconButton(
                tooltip: 'Dismiss',
                icon: Icon(Icons.close, size: 18, color: fgColor),
                visualDensity: VisualDensity.compact,
                onPressed: _controller.clearSyncError,
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildDesktopSearchHeader(ThemeData theme) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
      child: Wrap(
        spacing: 12,
        runSpacing: 8,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          DesktopSearchFieldWithPopover(
            controller: _controller,
            searchController: _searchController,
            searchFocusNode: _searchFocusNode,
            portalController: _searchPortalController,
            onRevealTaxon: (taxId, {required keepPopoverOpen}) {
              _revealAndScroll(
                taxId,
                clearSearch: false,
                focusTree: !keepPopoverOpen,
              );
            },
            onDismissToTree: () => _treeFocusNode.requestFocus(),
            onSecondaryTapTaxon: (ctx, node, pos) => _openDesktopContextMenu(
              ctx,
              node,
              pos,
              includeLocateInTree: true,
            ),
            onSearchGoogle: _searchGoogleName,
            onAskGemini: _askGeminiForTaxon,
            onOpenNcbiTaxonomy: _openNcbiTaxonomy,
          ),
          SegmentedButton<NameFilter>(
            showSelectedIcon: false,
            segments: const [
              ButtonSegment(value: NameFilter.all, label: Text('All')),
              ButtonSegment(
                value: NameFilter.scientific,
                label: Text('Scientific'),
              ),
              ButtonSegment(value: NameFilter.common, label: Text('Common')),
            ],
            selected: {_controller.filter},
            onSelectionChanged: (sel) => _controller.setFilter(sel.first),
          ),
          FilterChip(
            label: const Text('Hide non-specific'),
            tooltip:
                'Applies to Tree, Search & Inspector: hide Candidatus, sp., '
                'incertae sedis, unclassified, uncultured, environmental samples, and metagenomes',
            selected: _controller.hideNonSpecific,
            onSelected: _controller.setHideNonSpecific,
          ),
          FilterChip(
            label: const Text('Hide subspecies'),
            tooltip:
                'Applies to Tree, Search & Inspector: hide everything below '
                'species level (subspecies, strains, etc.)',
            selected: _controller.hideSubspecies,
            onSelected: _controller.setHideSubspecies,
          ),
        ],
      ),
    );
  }

  Future<void> _toggleSpeakTaxon(
    BuildContext feedbackContext,
    String scientificName,
  ) async {
    if ((_speechService.isSpeaking || _speechService.isPreparing) &&
        _speechService.activeScientificName == scientificName) {
      await _speechService.stop();
      return;
    }

    final ok = await _speechService.speakScientificName(scientificName);
    if (!ok && feedbackContext.mounted) {
      final reason = _speechService.lastError;
      if (reason == null || reason.isEmpty) {
        return;
      }
      ScaffoldMessenger.of(feedbackContext)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(
            content: Text('Could not pronounce "$scientificName": $reason'),
          ),
        );
    }
  }

  Future<void> _searchGoogleName(
    BuildContext feedbackContext,
    String scientificName,
  ) async {
    final uri = buildGoogleSearchUri(scientificName);
    final ok = await openExternalUri(uri, launcher: widget.uriLauncher);
    if (!ok && feedbackContext.mounted) {
      ScaffoldMessenger.of(feedbackContext)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(content: Text('Could not open browser for $uri')),
        );
    }
  }

  Future<void> _openNcbiTaxonomy(
    BuildContext feedbackContext,
    int taxId,
  ) async {
    final uri = buildNcbiTaxonomyUri(taxId);
    final ok = await openExternalUri(uri, launcher: widget.uriLauncher);
    if (!ok && feedbackContext.mounted) {
      ScaffoldMessenger.of(feedbackContext)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(content: Text('Could not open browser for $uri')),
        );
    }
  }

  Future<void> _askGeminiForTaxon(
    BuildContext feedbackContext,
    TaxonNode taxon,
  ) async {
    final prompt = buildGeminiSummaryPrompt(taxon);
    Clipboard.setData(ClipboardData(text: prompt)).catchError((_) {});
    if (feedbackContext.mounted) {
      ScaffoldMessenger.of(feedbackContext)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          const SnackBar(
            content: Text('Prompt copied to clipboard — paste it in Gemini.'),
          ),
        );
    }
    final uri = buildGeminiUri();
    final ok = await openExternalUri(uri, launcher: widget.uriLauncher);
    if (!ok && feedbackContext.mounted) {
      ScaffoldMessenger.of(feedbackContext)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(content: Text('Could not open browser for $uri')),
        );
    }
  }

  Future<void> _shareTaxon(
    BuildContext feedbackContext,
    TaxonDetails details,
  ) async {
    final text = buildShareTaxonText(details);
    Rect? anchorRect;
    if (isMacOSPlatform) {
      final renderObj = feedbackContext.findRenderObject();
      if (renderObj is RenderBox && renderObj.hasSize) {
        final origin = renderObj.localToGlobal(Offset.zero);
        anchorRect = origin & renderObj.size;
      }
    }
    var shared = await AndroidPlatformBridge.shareText(
      text,
      subject: details.node.scientificName,
    );
    if (!shared && isMacOSPlatform) {
      shared = await MacosPlatformBridge.shareText(
        text,
        anchorRect: anchorRect,
      );
    }
    if (!shared) {
      Clipboard.setData(ClipboardData(text: text)).catchError((_) {});
      HapticFeedback.selectionClick();
      if (feedbackContext.mounted) {
        ScaffoldMessenger.of(feedbackContext)
          ..hideCurrentSnackBar()
          ..showSnackBar(
            SnackBar(
              content: Text(
                'Copied summary for "${details.node.scientificName}"',
              ),
            ),
          );
      }
    }
  }

  void _revealAndScroll(
    int taxId, {
    bool clearSearch = true,
    bool focusTree = true,
  }) {
    _controller.revealTaxon(taxId, clearSearch: clearSearch);
    if (focusTree) {
      _treeFocusNode.requestFocus();
    }
    _scrollTreeToTaxon(taxId);
  }

  void _scrollTreeToTaxon(int taxId) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final rows = _controller.visibleTreeRows;
      final idx = _controller.indexOfVisibleTaxon(taxId);
      if (idx == null || idx < 0 || idx >= rows.length) return;

      if (_treeScrollController.hasClients) {
        final pos = _treeScrollController.position;
        final targetY = (idx * _activeTreeRowExtent -
                pos.viewportDimension / 2 +
                _activeTreeRowExtent / 2)
            .clamp(0.0, pos.maxScrollExtent);
        _treeScrollController.jumpTo(targetY);
      }

      if (_treeHorizontalScrollController.hasClients) {
        final hPos = _treeHorizontalScrollController.position;
        final depth = rows[idx].$2;
        final targetX = (depth * _activeTreeIndent - 36.0)
            .clamp(0.0, hPos.maxScrollExtent);
        _treeHorizontalScrollController.jumpTo(targetX);
      }
    });
  }

  void _ensureTreeIndexVisible(int index, {int? depth}) {
    if (_treeScrollController.hasClients) {
      final pos = _treeScrollController.position;
      final top = index * _activeTreeRowExtent;
      final bottom = top + _activeTreeRowExtent;
      if (top < pos.pixels) {
        _treeScrollController.jumpTo(top.clamp(0.0, pos.maxScrollExtent));
      } else if (bottom > pos.pixels + pos.viewportDimension) {
        _treeScrollController.jumpTo(
          (bottom - pos.viewportDimension).clamp(0.0, pos.maxScrollExtent),
        );
      }
    }

    if (depth != null &&
        _controller.treeAutoFollowHorizontal &&
        _treeHorizontalScrollController.hasClients) {
      final hPos = _treeHorizontalScrollController.position;
      final rowX = depth * _activeTreeIndent;
      final visibleLeft = hPos.pixels + 12.0;
      final visibleRight = hPos.pixels + math.max(80.0, hPos.viewportDimension - 180.0);
      if (rowX < visibleLeft || rowX > visibleRight) {
        final targetX = (rowX - 36.0).clamp(0.0, hPos.maxScrollExtent);
        _treeHorizontalScrollController.jumpTo(targetX);
      }
    }
  }

  void _handleTreeTypeAhead(List<(TaxonNode, int)> rows, String char) {
    _typeAheadTimer?.cancel();
    _typeAheadBuffer = '$_typeAheadBuffer$char'.toLowerCase();
    _typeAheadTimer = Timer(const Duration(milliseconds: 700), () {
      _typeAheadBuffer = '';
    });

    final selectedId = _controller.selectedTaxId;
    final startIdx = (selectedId != null
            ? (_controller.indexOfVisibleTaxon(selectedId) ?? 0)
            : 0);
    // Start searching from the next row when single-char repeating, or current
    // row when extending a multi-char prefix.
    final searchStart = _typeAheadBuffer.length == 1
        ? (startIdx + 1) % rows.length
        : startIdx;

    for (int offset = 0; offset < rows.length; offset++) {
      final idx = (searchStart + offset) % rows.length;
      final name = rows[idx].$1.scientificName.toLowerCase();
      if (name.startsWith(_typeAheadBuffer)) {
        _controller.selectTaxon(rows[idx].$1.taxId, debounceRecord: true);
        _ensureTreeIndexVisible(idx, depth: rows[idx].$2);
        return;
      }
    }
  }

  KeyEventResult _handleTreeKeyEvent(
    List<(TaxonNode, int)> rows,
    KeyEvent event,
  ) {
    final key = event.logicalKey;
    final hw = HardwareKeyboard.instance;
    final isShift = hw.isShiftPressed;
    final isAlt = hw.isAltPressed;
    final isCtrl = hw.isControlPressed;
    final isMeta = hw.isMetaPressed;
    final isMac = isMacOSPlatform;

    // Toggle expand/collapse on Space release ONLY if the user did not perform
    // a Space+drag 2D pan while holding Space.
    if (event is KeyUpEvent) {
      if (key == LogicalKeyboardKey.space && rows.isNotEmpty) {
        final wasPan = _spacePanUsed;
        _spacePanUsed = false;
        if (!wasPan && !isCtrl && !isMeta && !isAlt) {
          final selectedId = _controller.selectedTaxId;
          final currentIndex = (selectedId != null
                  ? _controller.indexOfVisibleTaxon(selectedId)
                  : null) ??
              0;
          if (currentIndex >= 0 && currentIndex < rows.length) {
            final node = rows[currentIndex].$1;
            if (_controller.canExpandNode(node)) {
              _controller.toggleExpanded(node.taxId);
            }
          }
        }
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    }

    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    if (rows.isEmpty) return KeyEventResult.ignored;

    final isRepeat = event is KeyRepeatEvent;

    final selectedId = _controller.selectedTaxId;
    final currentIndex =
        (selectedId != null ? _controller.indexOfVisibleTaxon(selectedId) : null) ??
            0;

    if (key == LogicalKeyboardKey.space) {
      if (!isRepeat) {
        _spacePanUsed = false;
      }
      return KeyEventResult.handled;
    }

    // macOS Finder/Outline ergonomics for MacBooks without Home/End keys:
    // ⌘↑ jumps to parent, ⌘↓ expands or focuses clade, ⌥↑/⌥↓ jump to top/bottom.
    if (isMac && isMeta && !isAlt && !isCtrl && !isShift) {
      if (key == LogicalKeyboardKey.arrowUp) {
        final node = rows[currentIndex].$1;
        if (node.parentTaxId != node.taxId) {
          final parentIndex = _controller.indexOfVisibleTaxon(node.parentTaxId);
          if (parentIndex != null && parentIndex >= 0) {
            final parent = rows[parentIndex];
            _controller.selectTaxon(parent.$1.taxId, debounceRecord: isRepeat);
            _ensureTreeIndexVisible(parentIndex, depth: parent.$2);
          }
        }
        return KeyEventResult.handled;
      }
      if (key == LogicalKeyboardKey.arrowDown) {
        final node = rows[currentIndex].$1;
        if (_controller.canExpandNode(node)) {
          if (!_controller.expandedIds.contains(node.taxId)) {
            _controller.toggleExpanded(node.taxId);
          } else if (node.taxId != _controller.focusRootTaxId) {
            _focusSelectedClade();
          }
        }
        return KeyEventResult.handled;
      }
      if (key == LogicalKeyboardKey.digit0 && _controller.isCladeFocused) {
        _resetCladeFocus();
        return KeyEventResult.handled;
      }
    }

    if (isMac && isAlt && !isMeta && !isCtrl && !isShift) {
      if (key == LogicalKeyboardKey.arrowUp) {
        final target = rows.first;
        _controller.selectTaxon(target.$1.taxId);
        _ensureTreeIndexVisible(0, depth: target.$2);
        return KeyEventResult.handled;
      }
      if (key == LogicalKeyboardKey.arrowDown) {
        final lastIdx = rows.length - 1;
        final target = rows[lastIdx];
        _controller.selectTaxon(target.$1.taxId);
        _ensureTreeIndexVisible(lastIdx, depth: target.$2);
        return KeyEventResult.handled;
      }
    }

    if (key == LogicalKeyboardKey.arrowDown && !isAlt && !isCtrl && !isMeta) {
      final nextIndex = (currentIndex + 1).clamp(0, rows.length - 1);
      final target = rows[nextIndex];
      _controller.selectTaxon(target.$1.taxId, debounceRecord: isRepeat);
      _ensureTreeIndexVisible(nextIndex, depth: target.$2);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowUp && !isAlt && !isCtrl && !isMeta) {
      final prevIndex = (currentIndex - 1).clamp(0, rows.length - 1);
      final target = rows[prevIndex];
      _controller.selectTaxon(target.$1.taxId, debounceRecord: isRepeat);
      _ensureTreeIndexVisible(prevIndex, depth: target.$2);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.home) {
      final target = rows.first;
      _controller.selectTaxon(target.$1.taxId);
      _ensureTreeIndexVisible(0, depth: target.$2);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.end) {
      final lastIdx = rows.length - 1;
      final target = rows[lastIdx];
      _controller.selectTaxon(target.$1.taxId);
      _ensureTreeIndexVisible(lastIdx, depth: target.$2);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowRight) {
      if (isCtrl || isMeta || isAlt) {
        return KeyEventResult.ignored;
      }
      final node = rows[currentIndex].$1;
      if (isShift && _controller.canExpandNode(node)) {
        _controller.focusClade(node.taxId);
        if (_treeHorizontalScrollController.hasClients) {
          _treeHorizontalScrollController.jumpTo(0);
        }
        return KeyEventResult.handled;
      }
      if (_controller.canExpandNode(node)) {
        if (!_controller.expandedIds.contains(node.taxId)) {
          _controller.toggleExpanded(node.taxId);
        } else if (currentIndex + 1 < rows.length &&
            rows[currentIndex + 1].$1.parentTaxId == node.taxId) {
          final next = rows[currentIndex + 1];
          _controller.selectTaxon(next.$1.taxId, debounceRecord: isRepeat);
          _ensureTreeIndexVisible(currentIndex + 1, depth: next.$2);
        }
      }
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowLeft) {
      if (isCtrl || isMeta || (isAlt && !isShift)) {
        return KeyEventResult.ignored;
      }
      final node = rows[currentIndex].$1;
      if (isShift && isAlt) {
        _controller.collapseSiblingsOf(node.taxId);
        _scrollTreeToTaxon(node.taxId);
        return KeyEventResult.handled;
      }
      if (isShift && _controller.expandedIds.contains(node.taxId)) {
        _controller.collapseSubtree(node.taxId);
        return KeyEventResult.handled;
      }
      if (_controller.expandedIds.contains(node.taxId)) {
        _controller.toggleExpanded(node.taxId);
      } else if (node.parentTaxId != node.taxId) {
        final parentIndex = _controller.indexOfVisibleTaxon(node.parentTaxId);
        if (parentIndex != null && parentIndex >= 0) {
          final parent = rows[parentIndex];
          _controller.selectTaxon(parent.$1.taxId, debounceRecord: isRepeat);
          _ensureTreeIndexVisible(parentIndex, depth: parent.$2);
        }
      }
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.enter ||
        key == LogicalKeyboardKey.numpadEnter) {
      final node = rows[currentIndex].$1;
      if ((isCtrl || isMeta) && _controller.canExpandNode(node)) {
        _controller.focusClade(node.taxId);
        if (_treeHorizontalScrollController.hasClients) {
          _treeHorizontalScrollController.jumpTo(0);
        }
        return KeyEventResult.handled;
      }
      if (_controller.canExpandNode(node)) {
        _controller.toggleExpanded(node.taxId);
      }
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.pageDown && _treeScrollController.hasClients) {
      final pos = _treeScrollController.position;
      final pageRows =
          math.max(1, (pos.viewportDimension / _activeTreeRowExtent).floor() - 1);
      final nextIndex = (currentIndex + pageRows).clamp(0, rows.length - 1);
      final target = rows[nextIndex];
      _controller.selectTaxon(target.$1.taxId, debounceRecord: isRepeat);
      _ensureTreeIndexVisible(nextIndex, depth: target.$2);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.pageUp && _treeScrollController.hasClients) {
      final pos = _treeScrollController.position;
      final pageRows =
          math.max(1, (pos.viewportDimension / _activeTreeRowExtent).floor() - 1);
      final prevIndex = (currentIndex - pageRows).clamp(0, rows.length - 1);
      final target = rows[prevIndex];
      _controller.selectTaxon(target.$1.taxId, debounceRecord: isRepeat);
      _ensureTreeIndexVisible(prevIndex, depth: target.$2);
      return KeyEventResult.handled;
    }

    // Type-ahead jump within visible rows for printable characters (avoiding
    // reserved global keys '/' and 'p' when buffer is empty).
    if (!isCtrl && !isMeta && !isAlt && !isRepeat) {
      final ch = event.character;
      if (ch != null && ch.length == 1) {
        final code = ch.codeUnitAt(0);
        final isAlphaNum = (code >= 48 && code <= 57) ||
            (code >= 65 && code <= 90) ||
            (code >= 97 && code <= 122);
        if (isAlphaNum &&
            !(_typeAheadBuffer.isEmpty && (ch == 'p' || ch == 'P'))) {
          _handleTreeTypeAhead(rows, ch);
          return KeyEventResult.handled;
        }
      }
    }

    return KeyEventResult.ignored;
  }

  List<TaxonNode> _computeStickyAncestors(List<(TaxonNode, int)> rows) {
    if (_topVisibleTreeIndex <= 0 ||
        _topVisibleTreeIndex >= rows.length) {
      return const [];
    }
    final (topNode, topDepth) = rows[_topVisibleTreeIndex];
    if (topDepth <= 0) return const [];
    final ancestors = <TaxonNode>[];
    var cursorParentId = topNode.parentTaxId;
    var guard = 0;
    while (guard++ < 64) {
      final parent = _controller.nodeCache[cursorParentId];
      if (parent == null) break;
      ancestors.add(parent);
      if (parent.taxId == _controller.focusRootTaxId ||
          parent.parentTaxId == parent.taxId) {
        break;
      }
      cursorParentId = parent.parentTaxId;
    }
    return ancestors.reversed.toList(growable: false);
  }

  Set<int> _computeSelectedAncestorDepths(List<(TaxonNode, int)> rows) {
    final selectedDetails = _controller.selectedDetails;
    if (selectedDetails == null) return const {};
    final selectedLineageIds = {
      for (final n in selectedDetails.lineage) n.taxId,
    };
    final depths = <int>{};
    for (final r in rows) {
      if (selectedLineageIds.contains(r.$1.taxId)) {
        depths.add(r.$2);
      }
    }
    return depths;
  }

  Widget _buildTreePane(ThemeData theme, {required bool isCompact}) {
    final rows = _controller.visibleTreeRows;
    final maxDepth = _controller.visibleTreeMaxDepth;
    final isMac = isMacOSPlatform;
    final locateShortcut = formatPlatformShortcut(
      'L',
      primary: true,
      isMacOverride: isMac,
    );
    final collapseShortcut = formatPlatformShortcut(
      'E',
      primary: true,
      shift: true,
      isMacOverride: isMac,
    );

    final textScale =
        (MediaQuery.textScalerOf(context).scale(14.0) / 14.0).clamp(1.0, 1.6);
    final rowExtent = isCompact
        ? (_mobileTreeBaseRowExtent * textScale).roundToDouble()
        : (_desktopTreeBaseRowExtent * textScale).roundToDouble();
    final indent = isCompact ? _mobileTreeIndent : _desktopTreeIndent;
    _activeTreeRowExtent = rowExtent;
    _activeTreeIndent = indent;

    final stickyAncestors =
        !isCompact ? _computeStickyAncestors(rows) : const <TaxonNode>[];
    final activeGuideDepths =
        !isCompact ? _computeSelectedAncestorDepths(rows) : const <int>{};

    return Focus(
      focusNode: _treeFocusNode,
      onKeyEvent: (_, event) => _handleTreeKeyEvent(rows, event),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (!isCompact)
            AnimatedContainer(
              duration: const Duration(milliseconds: 120),
              height: 2,
              color: _treeFocusNode.hasFocus
                  ? theme.colorScheme.primary
                  : Colors.transparent,
            ),
          Padding(
            padding: EdgeInsets.fromLTRB(12, isCompact ? 2 : 4, 6, 2),
            child: Row(
              children: [
                Text(
                  'TAXONOMIC TREE',
                  style: theme.textTheme.labelSmall?.copyWith(
                    letterSpacing: 1.1,
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
                const Spacer(),
                if (isCompact) ...[
                  IconButton(
                    tooltip: 'Back',
                    visualDensity: VisualDensity.compact,
                    icon: const Icon(Icons.arrow_back, size: 18),
                    onPressed: _controller.canGoBack
                        ? () {
                            final taxId = _controller.goBack();
                            if (taxId != null) _scrollTreeToTaxon(taxId);
                          }
                        : null,
                  ),
                  IconButton(
                    tooltip: 'Forward',
                    visualDensity: VisualDensity.compact,
                    icon: const Icon(Icons.arrow_forward, size: 18),
                    onPressed: _controller.canGoForward
                        ? () {
                            final taxId = _controller.goForward();
                            if (taxId != null) _scrollTreeToTaxon(taxId);
                          }
                        : null,
                  ),
                ],
                IconButton(
                  key: const ValueKey('tree_locate_selected_button'),
                  tooltip: isCompact
                      ? 'Locate selected taxon'
                      : 'Locate selected taxon ($locateShortcut)',
                  visualDensity: VisualDensity.compact,
                  icon: const Icon(Icons.my_location_rounded, size: 18),
                  onPressed: _controller.selectedTaxId != null
                      ? () => _locateSelectedInTree(isWide: !isCompact)
                      : null,
                ),
                IconButton(
                  key: const ValueKey('tree_collapse_all_button'),
                  tooltip: isCompact
                      ? 'Collapse all branches'
                      : 'Collapse all branches ($collapseShortcut)',
                  visualDensity: VisualDensity.compact,
                  icon: const Icon(Icons.unfold_less_rounded, size: 18),
                  onPressed: _controller.expandedIds.length > 1
                      ? () => _collapseAllTreeBranches(isWide: !isCompact)
                      : null,
                ),
              ],
            ),
          ),
          if (_controller.isCladeFocused) _buildFocusCladeBar(theme),
          if (stickyAncestors.isNotEmpty)
            _buildStickyAncestorBar(theme, stickyAncestors),
          const Divider(height: 1),
          Expanded(
            child: LayoutBuilder(
              builder: (context, constraints) {
                final contentWidth = math.max(
                  constraints.maxWidth,
                  360.0 + maxDepth * indent,
                );
                return Scrollbar(
                  controller: _treeScrollController,
                  thumbVisibility: !isCompact && !isMac,
                  notificationPredicate: (n) =>
                      n.metrics.axis == Axis.vertical,
                  child: Scrollbar(
                    controller: _treeHorizontalScrollController,
                    thumbVisibility: !isCompact && !isMac,
                    notificationPredicate: (n) =>
                        n.metrics.axis == Axis.horizontal,
                    child: ScrollConfiguration(
                      behavior: ScrollConfiguration.of(context).copyWith(
                        scrollbars: false,
                      ),
                      child: TreePanSurface(
                        verticalController: _treeScrollController,
                        horizontalController: _treeHorizontalScrollController,
                        isDesktop: !isCompact,
                        leftDragEnabled: _controller.treeGrabPanEnabled,
                        onSpacePanUsed: () => _spacePanUsed = true,
                        child: SingleChildScrollView(
                          key: const PageStorageKey<String>(
                            'tree_horizontal_scroll',
                          ),
                          controller: _treeHorizontalScrollController,
                          scrollDirection: Axis.horizontal,
                          child: SizedBox(
                            width: contentWidth,
                            height: constraints.maxHeight,
                            child: ListView.builder(
                              key: const PageStorageKey<String>(
                                'tree_vertical_list',
                              ),
                              controller: _treeScrollController,
                              itemExtent: rowExtent,
                              itemCount: rows.length,
                              itemBuilder: (context, index) {
                                final (taxon, depth) = rows[index];
                                final hasChildren =
                                    _controller.canExpandNode(taxon);
                                final isExpanded = _controller.expandedIds
                                    .contains(taxon.taxId);
                                final isSelected =
                                    taxon.taxId == _controller.selectedTaxId;

                                return _buildTreeRow(
                                  context,
                                  theme,
                                  taxon: taxon,
                                  depth: depth,
                                  hasChildren: hasChildren,
                                  isExpanded: isExpanded,
                                  isSelected: isSelected,
                                  isCompact: isCompact,
                                  rowExtent: rowExtent,
                                  indent: indent,
                                  activeGuideDepths: activeGuideDepths,
                                );
                              },
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildFocusCladeBar(ThemeData theme) {
    final lineage = _controller.focusRootLineage;
    return Material(
      key: const ValueKey('tree_focus_clade_bar'),
      color: theme.colorScheme.secondaryContainer.withValues(alpha: 0.7),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(10, 4, 6, 4),
        child: Row(
          children: [
            Icon(
              Icons.center_focus_strong_outlined,
              size: 15,
              color: theme.colorScheme.onSecondaryContainer,
            ),
            const SizedBox(width: 6),
            Expanded(
              child: SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                reverse: true,
                child: Row(
                  children: [
                    for (int i = 0; i < lineage.length; i++) ...[
                      if (i > 0)
                        Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 2),
                          child: Icon(
                            Icons.chevron_right,
                            size: 14,
                            color: theme.colorScheme.onSecondaryContainer,
                          ),
                        ),
                      InkWell(
                        borderRadius: BorderRadius.circular(4),
                        onTap: i == lineage.length - 1
                            ? null
                            : () {
                                _controller.resetFocusRoot(lineage[i].taxId);
                                if (_treeHorizontalScrollController
                                    .hasClients) {
                                  _treeHorizontalScrollController.jumpTo(0);
                                }
                              },
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 4,
                            vertical: 2,
                          ),
                          child: Text(
                            lineage[i].scientificName,
                            style: theme.textTheme.labelSmall?.copyWith(
                              color: theme.colorScheme.onSecondaryContainer,
                              fontWeight: i == lineage.length - 1
                                  ? FontWeight.w700
                                  : FontWeight.w500,
                              fontStyle:
                                  isItalicizedBiologicalRank(lineage[i].rank)
                                      ? FontStyle.italic
                                      : FontStyle.normal,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
            Tooltip(
              message:
                  'Reset clade focus (${formatPlatformShortcut('0', primary: true)} / ${escapeKeyLabel()})',
              child: TextButton(
                key: const ValueKey('tree_reset_focus_button'),
                style: TextButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  foregroundColor: theme.colorScheme.onSecondaryContainer,
                ),
                onPressed: _resetCladeFocus,
                child: const Text('Reset'),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildStickyAncestorBar(
    ThemeData theme,
    List<TaxonNode> ancestors,
  ) {
    return Material(
      key: const ValueKey('tree_sticky_ancestor_bar'),
      color: theme.colorScheme.surfaceContainerLow,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 3),
        child: SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          reverse: true,
          child: Row(
            children: [
              for (int i = 0; i < ancestors.length; i++) ...[
                if (i > 0)
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 2),
                    child: Icon(
                      Icons.chevron_right,
                      size: 13,
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                InkWell(
                  borderRadius: BorderRadius.circular(4),
                  onTap: () => _revealAndScroll(
                    ancestors[i].taxId,
                    clearSearch: false,
                  ),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 3,
                      vertical: 1,
                    ),
                    child: Text(
                      ancestors[i].scientificName,
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                        fontStyle:
                            isItalicizedBiologicalRank(ancestors[i].rank)
                                ? FontStyle.italic
                                : FontStyle.normal,
                      ),
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildTreeRow(
    BuildContext rowContext,
    ThemeData theme, {
    required TaxonNode taxon,
    required int depth,
    required bool hasChildren,
    required bool isExpanded,
    required bool isSelected,
    required bool isCompact,
    required double rowExtent,
    required double indent,
    required Set<int> activeGuideDepths,
  }) {
    final chevronBoxWidth = isCompact ? 42.0 : 22.0;
    final leftPadding = (isCompact ? 4.0 : 6.0) + depth * indent;

    final nameWidget = Text(
      taxon.scientificName,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(
        fontSize: isCompact ? 14 : 13,
        fontWeight: isSelected ? FontWeight.w600 : FontWeight.normal,
        fontStyle: isItalicizedBiologicalRank(taxon.rank)
            ? FontStyle.italic
            : FontStyle.normal,
      ),
    );

    final selectionAlpha = isCompact
        ? 0.55
        : (_treeFocusNode.hasFocus ? 0.62 : 0.36);

    return GestureDetector(
      onSecondaryTapDown: !isCompact
          ? (details) => _openDesktopContextMenu(
                rowContext,
                taxon,
                details.globalPosition,
                includeTreeActions: true,
              )
          : null,
      child: InkWell(
        canRequestFocus: false,
        onTapDown: !isCompact && isMacOSPlatform
            ? (details) {
                if (HardwareKeyboard.instance.isControlPressed) {
                  _ignoreNextTreeTap = true;
                  _openDesktopContextMenu(
                    rowContext,
                    taxon,
                    details.globalPosition,
                    includeTreeActions: true,
                  );
                }
              }
            : null,
        onTap: () {
          if (_ignoreNextTreeTap) {
            _ignoreNextTreeTap = false;
            return;
          }
          _treeFocusNode.requestFocus();
          if (isCompact) {
            if (isSelected && hasChildren) {
              HapticFeedback.selectionClick();
              _controller.toggleExpanded(taxon.taxId);
            } else {
              _controller.selectTaxon(taxon.taxId);
            }
            return;
          }
          // Desktop: 0 ms single-click selection + double-click branch toggle
          // without DoubleTapGestureRecognizer's 300 ms click delay.
          final now = DateTime.now();
          final isDoubleClick = hasChildren &&
              _lastTreeTapTaxId == taxon.taxId &&
              _lastTreeTapTime != null &&
              now.difference(_lastTreeTapTime!) <=
                  const Duration(milliseconds: 400);
          if (isDoubleClick) {
            _lastTreeTapTaxId = null;
            _lastTreeTapTime = null;
            _controller.toggleExpanded(taxon.taxId);
          } else {
            _lastTreeTapTaxId = taxon.taxId;
            _lastTreeTapTime = now;
            _controller.selectTaxon(taxon.taxId);
          }
        },
        onLongPress: isCompact ? () => _openQuickActions(taxon) : null,
        child: CustomPaint(
          painter: depth > 0
              ? _TreeDepthGuidePainter(
                  depth: depth,
                  indent: indent,
                  baseOffset: isCompact ? 24.0 : 16.0,
                  color:
                      theme.colorScheme.outlineVariant.withValues(alpha: 0.35),
                  activeColor:
                      theme.colorScheme.primary.withValues(alpha: 0.45),
                  activeDepths: activeGuideDepths,
                )
              : null,
          child: Container(
            decoration: isSelected
                ? BoxDecoration(
                    color: theme.colorScheme.primaryContainer
                        .withValues(alpha: selectionAlpha),
                    border: Border(
                      left: BorderSide(
                        color: theme.colorScheme.primary,
                        width: 3,
                      ),
                    ),
                  )
                : null,
            padding: EdgeInsets.only(left: leftPadding, right: 10),
            child: Row(
              children: [
                SizedBox(
                  width: chevronBoxWidth,
                  height: rowExtent,
                  child: hasChildren
                      ? InkResponse(
                          canRequestFocus: false,
                          radius: isCompact ? 22 : 12,
                          onTap: () {
                            _treeFocusNode.requestFocus();
                            if (isCompact) {
                              HapticFeedback.selectionClick();
                            }
                            _controller.toggleExpanded(taxon.taxId);
                          },
                          child: Center(
                            child: Icon(
                              isExpanded
                                  ? Icons.expand_more
                                  : Icons.chevron_right,
                              size: isCompact ? 20 : 16,
                              color: theme.colorScheme.onSurfaceVariant,
                            ),
                          ),
                        )
                      : const SizedBox.shrink(),
                ),
                const SizedBox(width: 2),
                Flexible(
                  child: isCompact
                      ? nameWidget
                      : Tooltip(
                          message:
                              '${taxon.scientificName} (${taxon.rank}, TaxID: ${taxon.taxId})',
                          waitDuration: const Duration(milliseconds: 700),
                          child: nameWidget,
                        ),
                ),
                if (taxon.rank != 'no rank') ...[
                  const SizedBox(width: 6),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 6,
                      vertical: 1.5,
                    ),
                    decoration: BoxDecoration(
                      color: theme.colorScheme.surfaceContainerHighest,
                      borderRadius: BorderRadius.circular(5),
                    ),
                    child: Text(
                      taxon.rank,
                      style: theme.textTheme.labelSmall?.copyWith(
                        fontSize: isCompact ? 11 : 10,
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }

  static String _formatCount(int n) {
    if (n >= 1000000) return '${(n / 1000000).toStringAsFixed(1)}M';
    if (n >= 1000) return '${(n / 1000).toStringAsFixed(1)}K';
    return '$n';
  }
}

class _TreeDepthGuidePainter extends CustomPainter {
  const _TreeDepthGuidePainter({
    required this.depth,
    required this.indent,
    required this.baseOffset,
    required this.color,
    required this.activeColor,
    required this.activeDepths,
  });

  final int depth;
  final double indent;
  final double baseOffset;
  final Color color;
  final Color activeColor;
  final Set<int> activeDepths;

  @override
  void paint(Canvas canvas, Size size) {
    final defaultPaint = Paint()
      ..color = color
      ..strokeWidth = 1.0;
    final activePaint = Paint()
      ..color = activeColor
      ..strokeWidth = 1.5;

    for (int level = 0; level < depth; level++) {
      final x = baseOffset + level * indent;
      final paint =
          activeDepths.contains(level) ? activePaint : defaultPaint;
      canvas.drawLine(Offset(x, 0), Offset(x, size.height), paint);
    }
  }

  @override
  bool shouldRepaint(_TreeDepthGuidePainter oldDelegate) {
    return depth != oldDelegate.depth ||
        indent != oldDelegate.indent ||
        baseOffset != oldDelegate.baseOffset ||
        color != oldDelegate.color ||
        activeColor != oldDelegate.activeColor ||
        activeDepths.length != oldDelegate.activeDepths.length;
  }
}
