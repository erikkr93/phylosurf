import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../data/models.dart';
import '../services/taxon_speech_service.dart';
import '../state/taxonomy_controller.dart';
import '../utils/clipboard_helper.dart';
import '../utils/external_links.dart';
import '../utils/platform_shortcuts.dart';

const int _kInitialChipsPerGroup = 8;
const int _kChildFilterThreshold = 25;

const Set<String> _kVerboseNameClasses = {
  'authority',
  'type material',
  'includes',
  'in-part',
};

/// Shows the swipe-dismissible, live-updating Taxon Inspector bottom sheet on
/// compact mobile viewports.
Future<void> showTaxonInspectorSheet({
  required BuildContext context,
  required TaxonomyController controller,
  required TaxonSpeechService speechService,
  required Future<void> Function(
    BuildContext feedbackContext,
    String scientificName,
  ) onToggleSpeak,
  required Future<void> Function(
    BuildContext feedbackContext,
    String scientificName,
  ) onSearchGoogle,
  required Future<void> Function(
    BuildContext feedbackContext,
    TaxonNode taxon,
  ) onAskGemini,
  required Future<void> Function(
    BuildContext feedbackContext,
    int taxId,
  ) onOpenNcbiTaxonomy,
  required Future<void> Function(
    BuildContext feedbackContext,
    TaxonDetails details,
  ) onShareTaxon,
  required void Function(int taxId) onLocateInTree,
  Future<void> Function(
    BuildContext feedbackContext,
    TaxonNode taxon,
  )? onExportPdf,
}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    showDragHandle: true,
    clipBehavior: Clip.antiAlias,
    builder: (sheetContext) {
      return _TaxonInspectorSheetHost(
        controller: controller,
        speechService: speechService,
        onToggleSpeak: onToggleSpeak,
        onSearchGoogle: onSearchGoogle,
        onAskGemini: onAskGemini,
        onOpenNcbiTaxonomy: onOpenNcbiTaxonomy,
        onShareTaxon: onShareTaxon,
        onExportPdf: onExportPdf,
        onLocateInTree: (taxId) {
          Navigator.of(sheetContext).pop();
          onLocateInTree(taxId);
        },
        onClose: () => Navigator.of(sheetContext).pop(),
      );
    },
  );
}

class _TaxonInspectorSheetHost extends StatefulWidget {
  const _TaxonInspectorSheetHost({
    required this.controller,
    required this.speechService,
    required this.onToggleSpeak,
    required this.onSearchGoogle,
    required this.onAskGemini,
    required this.onOpenNcbiTaxonomy,
    required this.onShareTaxon,
    required this.onLocateInTree,
    required this.onClose,
    this.onExportPdf,
  });

  final TaxonomyController controller;
  final TaxonSpeechService speechService;
  final Future<void> Function(
    BuildContext feedbackContext,
    String scientificName,
  ) onToggleSpeak;
  final Future<void> Function(
    BuildContext feedbackContext,
    String scientificName,
  ) onSearchGoogle;
  final Future<void> Function(
    BuildContext feedbackContext,
    TaxonNode taxon,
  ) onAskGemini;
  final Future<void> Function(
    BuildContext feedbackContext,
    int taxId,
  ) onOpenNcbiTaxonomy;
  final Future<void> Function(
    BuildContext feedbackContext,
    TaxonDetails details,
  ) onShareTaxon;
  final void Function(int taxId) onLocateInTree;
  final VoidCallback onClose;
  final Future<void> Function(
    BuildContext feedbackContext,
    TaxonNode taxon,
  )? onExportPdf;

  @override
  State<_TaxonInspectorSheetHost> createState() =>
      _TaxonInspectorSheetHostState();
}

class _TaxonInspectorSheetHostState extends State<_TaxonInspectorSheetHost> {
  int? _lastTaxId;
  bool _closingForWideLayout = false;
  ScrollController? _attachedSheetController;

  @override
  void initState() {
    super.initState();
    _lastTaxId = widget.controller.selectedTaxId;
  }

  void _scrollToTopIfTaxonChanged() {
    final currentTaxId = widget.controller.selectedTaxId;
    if (currentTaxId == _lastTaxId) return;
    _lastTaxId = currentTaxId;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final sc = _attachedSheetController;
      if (mounted && sc != null && sc.hasClients && sc.offset > 0) {
        sc.jumpTo(0);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    final isWideNow = size.width >= 720 && size.height >= 480;
    if (isWideNow && !_closingForWideLayout) {
      _closingForWideLayout = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          Navigator.of(context).maybePop();
        }
      });
    }

    return DraggableScrollableSheet(
      initialChildSize: 0.76,
      minChildSize: 0.30,
      maxChildSize: 0.96,
      snap: true,
      snapSizes: const [0.76, 0.96],
      expand: false,
      builder: (sheetContext, sheetScrollController) {
        _attachedSheetController = sheetScrollController;
        return ScaffoldMessenger(
          child: Scaffold(
            backgroundColor: Colors.transparent,
            body: ListenableBuilder(
              listenable: widget.controller,
              builder: (innerContext, _) {
                _scrollToTopIfTaxonChanged();
                return TaxonInspectorView(
                  controller: widget.controller,
                  speechService: widget.speechService,
                  scrollController: sheetScrollController,
                  isCompact: true,
                  isSheet: true,
                  onSelectTaxon: (taxId) {
                    widget.controller.revealTaxon(taxId, clearSearch: false);
                  },
                  onLocateInTree: () {
                    final taxId = widget.controller.selectedTaxId;
                    if (taxId != null) {
                      widget.onLocateInTree(taxId);
                    }
                  },
                  onCloseSheet: widget.onClose,
                  onToggleSpeak: widget.onToggleSpeak,
                  onSearchGoogle: widget.onSearchGoogle,
                  onAskGemini: widget.onAskGemini,
                  onOpenNcbiTaxonomy: widget.onOpenNcbiTaxonomy,
                  onShareTaxon: widget.onShareTaxon,
                  onExportPdf: widget.onExportPdf,
                );
              },
            ),
          ),
        );
      },
    );
  }
}

/// Virtualized, responsive Taxon Inspector shared between the wide desktop
/// split-pane and the mobile swipeable bottom sheet.
class TaxonInspectorView extends StatefulWidget {
  const TaxonInspectorView({
    super.key,
    required this.controller,
    required this.speechService,
    required this.onSelectTaxon,
    required this.onToggleSpeak,
    required this.onSearchGoogle,
    required this.onAskGemini,
    required this.onOpenNcbiTaxonomy,
    required this.onShareTaxon,
    this.onExportPdf,
    this.scrollController,
    this.focusNode,
    this.isCompact = false,
    this.isSheet = false,
    this.onLocateInTree,
    this.onCloseSheet,
    this.onSecondaryTapTaxon,
  });

  final TaxonomyController controller;
  final TaxonSpeechService speechService;
  final ScrollController? scrollController;
  final FocusNode? focusNode;
  final bool isCompact;
  final bool isSheet;
  final void Function(int taxId) onSelectTaxon;
  final VoidCallback? onLocateInTree;
  final VoidCallback? onCloseSheet;
  final void Function(
    BuildContext context,
    TaxonNode node,
    Offset globalPosition,
  )? onSecondaryTapTaxon;
  final Future<void> Function(
    BuildContext feedbackContext,
    String scientificName,
  ) onToggleSpeak;
  final Future<void> Function(
    BuildContext feedbackContext,
    String scientificName,
  ) onSearchGoogle;
  final Future<void> Function(
    BuildContext feedbackContext,
    TaxonNode taxon,
  ) onAskGemini;
  final Future<void> Function(
    BuildContext feedbackContext,
    int taxId,
  ) onOpenNcbiTaxonomy;
  final Future<void> Function(
    BuildContext feedbackContext,
    TaxonDetails details,
  ) onShareTaxon;
  final Future<void> Function(
    BuildContext feedbackContext,
    TaxonNode taxon,
  )? onExportPdf;

  @override
  State<TaxonInspectorView> createState() => _TaxonInspectorViewState();
}

class _TaxonInspectorViewState extends State<TaxonInspectorView> {
  final TextEditingController _childFilterController = TextEditingController();
  final ScrollController _lineageScrollController = ScrollController();
  final Set<String> _expandedNameGroups = <String>{};
  bool _lineageExpanded = false;
  bool _suppressNextTaxonTap = false;
  String _childFilterQuery = '';
  int? _lastTaxId;
  List<TaxonNode>? _cachedAllChildren;
  String _cachedFilterLower = '';
  List<TaxonNode> _cachedFilteredChildren = const <TaxonNode>[];

  @override
  void dispose() {
    _childFilterController.dispose();
    _lineageScrollController.dispose();
    super.dispose();
  }

  void _syncTaxonState(int? taxId) {
    if (_lastTaxId == taxId) return;
    _lastTaxId = taxId;
    _expandedNameGroups.clear();
    _lineageExpanded = false;
    _childFilterQuery = '';
    _childFilterController.clear();
    _cachedAllChildren = null;
    _cachedFilterLower = '';
    _cachedFilteredChildren = const <TaxonNode>[];
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (_lineageScrollController.hasClients &&
          _lineageScrollController.offset != 0) {
        _lineageScrollController.jumpTo(0);
      }
      if (!widget.isSheet) {
        final sc = widget.scrollController;
        if (sc != null && sc.hasClients && sc.offset > 0) {
          sc.jumpTo(0);
        }
      }
    });
  }

  bool _isEditableTextFocused() {
    final primary = FocusManager.instance.primaryFocus;
    final ctx = primary?.context;
    if (ctx == null) return false;
    final focusedWidget = ctx.widget;
    if (focusedWidget is EditableText) {
      return !focusedWidget.readOnly;
    }
    final editableState = ctx.findAncestorStateOfType<EditableTextState>();
    if (editableState != null) {
      return !editableState.widget.readOnly;
    }
    final editableAncestor =
        ctx.findAncestorWidgetOfExactType<EditableText>();
    if (editableAncestor != null) {
      return !editableAncestor.readOnly;
    }
    return false;
  }

  void _animateScrollTo(ScrollController sc, double target) {
    final pos = sc.position;
    sc.animateTo(
      target.clamp(0.0, pos.maxScrollExtent),
      duration: const Duration(milliseconds: 140),
      curve: Curves.easeOutCubic,
    );
  }

  KeyEventResult _handleKeyEvent(KeyEvent event) {
    if (_isEditableTextFocused()) {
      return KeyEventResult.ignored;
    }
    final sc = widget.scrollController;
    if (sc == null || !sc.hasClients) return KeyEventResult.ignored;
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }

    final pos = sc.position;
    final key = event.logicalKey;
    final hw = HardwareKeyboard.instance;
    final isMeta = hw.isMetaPressed;
    final isAlt = hw.isAltPressed;
    final isControl = hw.isControlPressed;
    const lineStep = 48.0;
    final pageStep = pos.viewportDimension * 0.85;

    if (isMacOSPlatform && isMeta && !isAlt && !isControl) {
      if (key == LogicalKeyboardKey.arrowUp) {
        _animateScrollTo(sc, 0.0);
        return KeyEventResult.handled;
      }
      if (key == LogicalKeyboardKey.arrowDown) {
        _animateScrollTo(sc, pos.maxScrollExtent);
        return KeyEventResult.handled;
      }
    }

    if (!isMeta && !isAlt && !isControl) {
      if (key == LogicalKeyboardKey.arrowDown) {
        sc.jumpTo((pos.pixels + lineStep).clamp(0.0, pos.maxScrollExtent));
        return KeyEventResult.handled;
      }
      if (key == LogicalKeyboardKey.arrowUp) {
        sc.jumpTo((pos.pixels - lineStep).clamp(0.0, pos.maxScrollExtent));
        return KeyEventResult.handled;
      }
    }
    if (key == LogicalKeyboardKey.pageDown) {
      _animateScrollTo(sc, pos.pixels + pageStep);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.pageUp) {
      _animateScrollTo(sc, pos.pixels - pageStep);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.home) {
      _animateScrollTo(sc, 0.0);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.end) {
      _animateScrollTo(sc, pos.maxScrollExtent);
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  bool _consumeSuppressedTaxonTap() {
    if (_suppressNextTaxonTap ||
        (isMacOSPlatform && HardwareKeyboard.instance.isControlPressed)) {
      _suppressNextTaxonTap = false;
      return true;
    }
    return false;
  }

  Widget _wrapTaxonContextTarget({
    required BuildContext context,
    required TaxonNode node,
    required Widget child,
  }) {
    final onSecondary = widget.onSecondaryTapTaxon;
    if (onSecondary == null) return child;
    return Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: (event) {
        if (isMacOSPlatform &&
            (event.buttons & kPrimaryButton) != 0 &&
            HardwareKeyboard.instance.isControlPressed) {
          _suppressNextTaxonTap = true;
          onSecondary(context, node, event.position);
        } else {
          _suppressNextTaxonTap = false;
        }
      },
      child: GestureDetector(
        onSecondaryTapDown: (details) =>
            onSecondary(context, node, details.globalPosition),
        child: child,
      ),
    );
  }

  void _copyText(BuildContext context, String text, String feedback) {
    unawaited(copyTextWithSnackBar(context, text, feedback, haptic: true));
  }

  List<TaxonNode> _getFilteredChildren(
    List<TaxonNode> allChildren,
    String filterLower,
  ) {
    if (filterLower.isEmpty) {
      _cachedAllChildren = allChildren;
      _cachedFilterLower = '';
      _cachedFilteredChildren = allChildren;
      return allChildren;
    }
    if (identical(allChildren, _cachedAllChildren) &&
        filterLower == _cachedFilterLower) {
      return _cachedFilteredChildren;
    }
    final filtered = allChildren
        .where(
          (c) =>
              c.scientificName.toLowerCase().contains(filterLower) ||
              c.rank.toLowerCase().contains(filterLower) ||
              '${c.taxId}'.contains(filterLower),
        )
        .toList(growable: false);
    _cachedAllChildren = allChildren;
    _cachedFilterLower = filterLower;
    _cachedFilteredChildren = filtered;
    return filtered;
  }

  String _childSubtitle(TaxonNode child) {
    final childCountLabel = _formatChildCount(child.childCount);
    if (!widget.controller.canExpandNode(child) && child.childCount > 0) {
      return 'TaxID: ${child.taxId} • ${child.rank} • $childCountLabel (hidden)';
    }
    return 'TaxID: ${child.taxId} • ${child.rank} • $childCountLabel';
  }

  void _nudgeLineage(double delta) {
    if (!_lineageScrollController.hasClients) return;
    final pos = _lineageScrollController.position;
    // Because reverse: true, positive delta scrolls toward root (left).
    final target = (pos.pixels + delta).clamp(0.0, pos.maxScrollExtent);
    _lineageScrollController.animateTo(
      target,
      duration: const Duration(milliseconds: 180),
      curve: Curves.easeOutCubic,
    );
  }

  static String _formatChildCount(int count) =>
      count == 1 ? '1 child' : '$count children';

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final details = widget.controller.selectedDetails;
    _syncTaxonState(details?.node.taxId);

    if (details == null) {
      return const Center(child: Text('Select a taxon to inspect.'));
    }

    final selected = details.node;
    final lineage = details.lineage;
    final allChildren = details.children;
    final hiddenChildCount =
        (selected.childCount - allChildren.length).clamp(0, selected.childCount);
    final primaryCommonName = findPrimaryCommonName(details.names);
    final isBookmarked = widget.controller.isBookmarked(selected.taxId);
    final horizontalPad = widget.isCompact ? 16.0 : 24.0;
    final bottomSafeInset = MediaQuery.viewPaddingOf(context).bottom;

    final groupedNames = <String, List<String>>{};
    var skippedPrimaryCommon = false;
    for (final n in details.names) {
      if (n.nameClass == 'scientific name') continue;
      if (!skippedPrimaryCommon &&
          primaryCommonName != null &&
          n.nameTxt == primaryCommonName &&
          (n.nameClass == 'genbank common name' ||
              n.nameClass == 'common name')) {
        skippedPrimaryCommon = true;
        continue;
      }
      groupedNames.putIfAbsent(n.nameClass, () => <String>[]).add(n.nameTxt);
    }

    final filterLower = _childFilterQuery.trim().toLowerCase();
    final filteredChildren = _getFilteredChildren(allChildren, filterLower);
    final showChildrenSection =
        allChildren.isNotEmpty || _childFilterQuery.isNotEmpty;

    Widget buildContent(BoxConstraints constraints) {
      final useTwoColumnGrid =
          !widget.isCompact && constraints.maxWidth >= 900;
      final rightContentPad = !widget.isCompact && constraints.maxWidth > 1120
          ? (constraints.maxWidth - 1120) + horizontalPad
          : horizontalPad;

      Widget wrapReadable(Widget child) {
        if (widget.isCompact) return child;
        return Align(
          alignment: Alignment.topLeft,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 960),
            child: child,
          ),
        );
      }

      final isMac = isMacOSPlatform;
      final hasExplicitScrollbar =
          !widget.isCompact && widget.scrollController != null;

      Widget scrollView = CustomScrollView(
        controller: widget.scrollController,
        scrollBehavior: hasExplicitScrollbar
            ? ScrollConfiguration.of(context).copyWith(scrollbars: false)
            : null,
        keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
        slivers: [
          SliverPadding(
            padding: EdgeInsets.fromLTRB(
              horizontalPad,
              widget.isSheet ? 0 : 18,
              horizontalPad,
              0,
            ),
            sliver: SliverToBoxAdapter(
              child: wrapReadable(
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (widget.isSheet) ...[
                      _buildSheetActionBar(
                        context,
                        theme,
                        selected: selected,
                        commonName: primaryCommonName,
                        isBookmarked: isBookmarked,
                      ),
                      const SizedBox(height: 8),
                    ],
                    _buildHeaderSection(
                      context,
                      theme,
                      selected: selected,
                      primaryCommonName: primaryCommonName,
                      hiddenChildCount: hiddenChildCount,
                      isBookmarked: isBookmarked,
                    ),
                    const SizedBox(height: 14),
                    _buildQuickActionsRow(
                      context,
                      theme,
                      details: details,
                      selected: selected,
                      lineage: lineage,
                    ),
                    if (lineage.isNotEmpty) ...[
                      const SizedBox(height: 18),
                      _buildLineageSection(context, theme, lineage),
                    ],
                    if (groupedNames.isNotEmpty) ...[
                      const SizedBox(height: 18),
                      for (final entry in groupedNames.entries) ...[
                        _buildNameGroup(context, theme, entry.key, entry.value),
                        const SizedBox(height: 14),
                      ],
                    ] else
                      const SizedBox(height: 18),
                    if (showChildrenSection) ...[
                      Text(
                        hiddenChildCount > 0
                            ? 'Direct Children (${allChildren.length} of ${selected.childCount}, $hiddenChildCount hidden)'
                            : 'Direct Children (${selected.childCount})',
                        style: theme.textTheme.titleMedium,
                      ),
                      if (allChildren.length > _kChildFilterThreshold ||
                          _childFilterQuery.isNotEmpty) ...[
                        const SizedBox(height: 8),
                        ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 420),
                          child: TextField(
                            key: const ValueKey('inspector_child_filter_field'),
                            controller: _childFilterController,
                            onChanged: (v) =>
                                setState(() => _childFilterQuery = v),
                            decoration: InputDecoration(
                              hintText: 'Filter ${allChildren.length} children...',
                              prefixIcon:
                                  const Icon(Icons.filter_list, size: 20),
                              suffixIcon: _childFilterQuery.isNotEmpty
                                  ? IconButton(
                                      tooltip: 'Clear filter',
                                      icon: const Icon(Icons.close, size: 18),
                                      onPressed: () {
                                        _childFilterController.clear();
                                        setState(() => _childFilterQuery = '');
                                      },
                                    )
                                  : null,
                              isDense: true,
                              border: const OutlineInputBorder(),
                            ),
                          ),
                        ),
                      ],
                      const SizedBox(height: 8),
                    ],
                  ],
                ),
              ),
            ),
          ),
          if (showChildrenSection)
            if (filteredChildren.isEmpty)
              SliverPadding(
                padding: EdgeInsets.symmetric(horizontal: horizontalPad),
                sliver: SliverToBoxAdapter(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 12),
                    child: Text(
                      'No children match "$_childFilterQuery".',
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                ),
              )
            else if (useTwoColumnGrid)
              SliverPadding(
                padding: EdgeInsets.fromLTRB(
                  horizontalPad,
                  0,
                  rightContentPad,
                  0,
                ),
                sliver: SliverGrid(
                  gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: 2,
                    mainAxisSpacing: 8,
                    crossAxisSpacing: 10,
                    mainAxisExtent: 64,
                  ),
                  delegate: SliverChildBuilderDelegate(
                    (context, index) => _buildChildCard(
                      context,
                      theme,
                      filteredChildren[index],
                    ),
                    childCount: filteredChildren.length,
                  ),
                ),
              )
            else
              SliverPadding(
                padding: EdgeInsets.fromLTRB(
                  horizontalPad,
                  0,
                  rightContentPad,
                  0,
                ),
                sliver: SliverPrototypeExtentList.builder(
                  itemCount: filteredChildren.length,
                  prototypeItem: _buildPrototypeChildRow(theme),
                  itemBuilder: (context, index) {
                    final child = filteredChildren[index];
                    final isItalic = isItalicizedBiologicalRank(child.rank);
                    final isFirst = index == 0;
                    final isLast = index == filteredChildren.length - 1;
                    Widget tile = ListTile(
                      dense: !widget.isCompact,
                      title: Text(
                        child.scientificName,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontStyle:
                              isItalic ? FontStyle.italic : FontStyle.normal,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                      subtitle: Text(
                        _childSubtitle(child),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      trailing: const Icon(Icons.chevron_right, size: 18),
                      onTap: () {
                        if (_consumeSuppressedTaxonTap()) return;
                        widget.onSelectTaxon(child.taxId);
                      },
                    );
                    if (!isLast) {
                      tile = DecoratedBox(
                        position: DecorationPosition.foreground,
                        decoration: BoxDecoration(
                          border: Border(
                            bottom: BorderSide(
                              color: theme.colorScheme.outlineVariant
                                  .withValues(alpha: 0.6),
                            ),
                          ),
                        ),
                        child: tile,
                      );
                    }
                    return _wrapTaxonContextTarget(
                      context: context,
                      node: child,
                      child: Material(
                        color: theme.colorScheme.surfaceContainerLow,
                        borderRadius: BorderRadius.vertical(
                          top: isFirst
                              ? const Radius.circular(12)
                              : Radius.zero,
                          bottom:
                              isLast ? const Radius.circular(12) : Radius.zero,
                        ),
                        clipBehavior: Clip.antiAlias,
                        child: tile,
                      ),
                    );
                  },
                ),
              ),
          SliverToBoxAdapter(
            child: SizedBox(height: bottomSafeInset + 24),
          ),
        ],
      );

      if (hasExplicitScrollbar) {
        scrollView = Scrollbar(
          controller: widget.scrollController,
          thumbVisibility: !isMac,
          child: scrollView,
        );
      }

      if (widget.focusNode != null) {
        return Focus(
          focusNode: widget.focusNode,
          onKeyEvent: (_, event) => _handleKeyEvent(event),
          child: GestureDetector(
            behavior: HitTestBehavior.translucent,
            onTap: () => widget.focusNode?.requestFocus(),
            child: scrollView,
          ),
        );
      }

      return scrollView;
    }

    return LayoutBuilder(
      builder: (context, constraints) => buildContent(constraints),
    );
  }

  Widget _buildPrototypeChildRow(ThemeData theme) {
    return Material(
      color: theme.colorScheme.surfaceContainerLow,
      child: ListTile(
        dense: !widget.isCompact,
        title: const Text(
          'Prototype taxon',
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(fontWeight: FontWeight.w500),
        ),
        subtitle: const Text(
          'TaxID: 1 • species • 0 children',
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        trailing: const Icon(Icons.chevron_right, size: 18),
      ),
    );
  }

  Widget _buildChildCard(
    BuildContext context,
    ThemeData theme,
    TaxonNode child,
  ) {
    final isItalic = isItalicizedBiologicalRank(child.rank);
    final subtitleText = _childSubtitle(child);

    return _wrapTaxonContextTarget(
      context: context,
      node: child,
      child: Material(
        color: theme.colorScheme.surfaceContainerLow,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(10),
          side: BorderSide(
            color: theme.colorScheme.outlineVariant.withValues(alpha: 0.5),
          ),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: () {
            if (_consumeSuppressedTaxonTap()) return;
            widget.onSelectTaxon(child.taxId);
          },
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        child.scientificName,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodyMedium?.copyWith(
                          fontWeight: FontWeight.w600,
                          fontStyle:
                              isItalic ? FontStyle.italic : FontStyle.normal,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        subtitleText,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 6),
                Icon(
                  Icons.chevron_right,
                  size: 18,
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildSheetActionBar(
    BuildContext context,
    ThemeData theme, {
    required TaxonNode selected,
    required String? commonName,
    required bool isBookmarked,
  }) {
    return Row(
      children: [
        IconButton(
          tooltip: 'Previous taxon',
          visualDensity: VisualDensity.compact,
          icon: const Icon(Icons.arrow_back, size: 20),
          onPressed: widget.controller.canGoBack
              ? () => widget.controller.goBack()
              : null,
        ),
        IconButton(
          tooltip: 'Next taxon',
          visualDensity: VisualDensity.compact,
          icon: const Icon(Icons.arrow_forward, size: 20),
          onPressed: widget.controller.canGoForward
              ? () => widget.controller.goForward()
              : null,
        ),
        const Spacer(),
        if (widget.onLocateInTree != null)
          IconButton(
            tooltip: 'Locate in tree',
            visualDensity: VisualDensity.compact,
            icon: const Icon(Icons.account_tree_outlined, size: 20),
            onPressed: widget.onLocateInTree,
          ),
        IconButton(
          tooltip: isBookmarked ? 'Remove bookmark' : 'Bookmark taxon',
          visualDensity: VisualDensity.compact,
          icon: Icon(
            isBookmarked ? Icons.bookmark : Icons.bookmark_border,
            color: isBookmarked ? theme.colorScheme.primary : null,
          ),
          onPressed: () {
            HapticFeedback.selectionClick();
            widget.controller.toggleBookmark(selected, commonName: commonName);
          },
        ),
        if (widget.onCloseSheet != null)
          IconButton(
            tooltip: 'Close',
            visualDensity: VisualDensity.compact,
            icon: const Icon(Icons.close),
            onPressed: widget.onCloseSheet,
          ),
      ],
    );
  }

  Widget _buildHeaderSection(
    BuildContext context,
    ThemeData theme, {
    required TaxonNode selected,
    required String? primaryCommonName,
    required int hiddenChildCount,
    required bool isBookmarked,
  }) {
    final titleStyle = (widget.isCompact
            ? theme.textTheme.headlineSmall
            : theme.textTheme.headlineMedium)
        ?.copyWith(
      fontWeight: FontWeight.w600,
      fontStyle: isItalicizedBiologicalRank(selected.rank)
          ? FontStyle.italic
          : FontStyle.normal,
    );
    final metaText = hiddenChildCount > 0
        ? 'NCBI TaxID: ${selected.taxId} • ${selected.childCount} direct child(ren) ($hiddenChildCount hidden)'
        : 'NCBI TaxID: ${selected.taxId} • ${selected.childCount} direct child(ren)';
    final metaStyle = theme.textTheme.bodyMedium?.copyWith(
      color: theme.colorScheme.onSurfaceVariant,
    );
    final isMac = isMacOSPlatform;
    final pronounceShortcutHint = isMac
        ? 'P / ${formatPlatformShortcut('P', primary: true, shift: true)}'
        : 'P';
    final bookmarkShortcut = formatPlatformShortcut('B', primary: true);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Wrap(
          spacing: 8,
          runSpacing: 6,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 3),
              decoration: BoxDecoration(
                color: theme.colorScheme.secondaryContainer,
                borderRadius: BorderRadius.circular(8),
              ),
              child: Text(
                selected.rank,
                style: theme.textTheme.labelMedium?.copyWith(
                  color: theme.colorScheme.onSecondaryContainer,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            if (widget.isCompact)
              Text(metaText, style: metaStyle)
            else
              SelectableText(metaText, style: metaStyle),
          ],
        ),
        const SizedBox(height: 8),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SelectableText(
                    selected.scientificName,
                    style: titleStyle,
                  ),
                  if (primaryCommonName != null) ...[
                    const SizedBox(height: 2),
                    if (widget.isCompact)
                      Text(
                        primaryCommonName,
                        style: theme.textTheme.titleMedium?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      )
                    else
                      SelectableText(
                        primaryCommonName,
                        style: theme.textTheme.titleMedium?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                  ],
                ],
              ),
            ),
            const SizedBox(width: 8),
            ListenableBuilder(
              listenable: widget.speechService,
              builder: (context, _) {
                final isActiveForThis =
                    widget.speechService.activeScientificName ==
                        selected.scientificName;
                final isPreparingThis =
                    isActiveForThis && widget.speechService.isPreparing;
                final isSpeakingThis =
                    isActiveForThis && widget.speechService.isSpeaking;
                return IconButton.filledTonal(
                  tooltip: isPreparingThis
                      ? (widget.speechService.statusMessage ??
                          'Preparing natural voice...')
                      : isSpeakingThis
                          ? (widget.isCompact
                              ? 'Stop pronunciation'
                              : 'Stop pronunciation ($pronounceShortcutHint)')
                          : (widget.isCompact
                              ? 'Pronounce scientific name'
                              : 'Pronounce scientific name ($pronounceShortcutHint)'),
                  constraints: const BoxConstraints.tightFor(
                    width: 48,
                    height: 48,
                  ),
                  icon: isPreparingThis
                      ? SizedBox(
                          width: 22,
                          height: 22,
                          child: CircularProgressIndicator(
                            value: widget.speechService.preparationProgress,
                            strokeWidth: 2.5,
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
                  onPressed: () =>
                      widget.onToggleSpeak(context, selected.scientificName),
                );
              },
            ),
            if (!widget.isSheet) ...[
              const SizedBox(width: 4),
              IconButton(
                tooltip: isBookmarked
                    ? 'Remove bookmark ($bookmarkShortcut)'
                    : 'Bookmark taxon ($bookmarkShortcut)',
                constraints: const BoxConstraints.tightFor(
                  width: 48,
                  height: 48,
                ),
                icon: Icon(
                  isBookmarked ? Icons.bookmark : Icons.bookmark_border,
                  color: isBookmarked ? theme.colorScheme.primary : null,
                ),
                onPressed: () {
                  HapticFeedback.selectionClick();
                  widget.controller.toggleBookmark(
                    selected,
                    commonName: primaryCommonName,
                  );
                },
              ),
            ],
          ],
        ),
        ListenableBuilder(
          listenable: widget.speechService,
          builder: (context, _) {
            final isActiveForThis =
                widget.speechService.activeScientificName ==
                    selected.scientificName;
            final isPreparingThis =
                isActiveForThis && widget.speechService.isPreparing;
            if (!isPreparingThis) {
              return const SizedBox.shrink();
            }
            return Padding(
              padding: const EdgeInsets.only(top: 10),
              child: Container(
                key: const ValueKey('inspector_tts_progress_banner'),
                padding: const EdgeInsets.fromLTRB(12, 8, 8, 8),
                decoration: BoxDecoration(
                  color: theme.colorScheme.secondaryContainer,
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            widget.speechService.statusMessage ??
                                'Preparing natural voice...',
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: theme.colorScheme.onSecondaryContainer,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                        ),
                        TextButton(
                          onPressed: () => widget.speechService.stop(),
                          child: const Text('Cancel'),
                        ),
                      ],
                    ),
                    const SizedBox(height: 4),
                    LinearProgressIndicator(
                      value: widget.speechService.preparationProgress,
                    ),
                  ],
                ),
              ),
            );
          },
        ),
      ],
    );
  }

  Widget _buildQuickActionsRow(
    BuildContext context,
    ThemeData theme, {
    required TaxonDetails details,
    required TaxonNode selected,
    required List<TaxonNode> lineage,
  }) {
    final lineageText = formatLineageText(lineage);
    final isMac = isMacOSPlatform;
    final isMobileShare = !kIsWeb &&
        (defaultTargetPlatform == TargetPlatform.android ||
            defaultTargetPlatform == TargetPlatform.iOS);
    final useNativeShare = isMac || isMobileShare;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            OutlinedButton.icon(
              onPressed: () =>
                  widget.onSearchGoogle(context, selected.scientificName),
              icon: const Icon(Icons.travel_explore, size: 16),
              label: const Text('Search Google'),
            ),
            Tooltip(
              message: 'Copies a prompt and opens Gemini in your browser',
              child: OutlinedButton.icon(
                onPressed: () => widget.onAskGemini(context, selected),
                icon: const Icon(Icons.auto_awesome, size: 16),
                label: const Text('Ask Gemini'),
              ),
            ),
            OutlinedButton.icon(
              onPressed: () =>
                  widget.onOpenNcbiTaxonomy(context, selected.taxId),
              icon: const Icon(Icons.biotech_outlined, size: 16),
              label: const Text('NCBI Taxonomy'),
            ),
          ],
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 6,
          runSpacing: 6,
          children: [
            ActionChip(
              tooltip:
                  'Copy scientific name (${formatPlatformShortcut('C', primary: true, shift: true)})',
              avatar: const Icon(Icons.copy, size: 15),
              label: const Text('Copy Name'),
              visualDensity: VisualDensity.compact,
              materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
              onPressed: () => _copyText(
                context,
                selected.scientificName,
                'Copied "${selected.scientificName}"',
              ),
            ),
            ActionChip(
              tooltip:
                  'Copy TaxID (${formatPlatformShortcut('I', primary: true, shift: true)})',
              avatar: const Icon(Icons.tag, size: 15),
              label: const Text('Copy TaxID'),
              visualDensity: VisualDensity.compact,
              materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
              onPressed: () => _copyText(
                context,
                '${selected.taxId}',
                'Copied TaxID ${selected.taxId}',
              ),
            ),
            if (lineageText.isNotEmpty)
              ActionChip(
                tooltip:
                    'Copy full lineage (${formatPlatformShortcut('L', primary: true, shift: true)})',
                avatar: const Icon(Icons.account_tree_outlined, size: 15),
                label: const Text('Copy Lineage'),
                visualDensity: VisualDensity.compact,
                materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                onPressed: () => _copyText(
                  context,
                  lineageText,
                  'Copied full lineage',
                ),
              ),
            Builder(
              builder: (btnContext) => ActionChip(
                tooltip: useNativeShare
                    ? 'Share taxon summary'
                    : 'Copy formatted summary to clipboard',
                avatar: Icon(
                  isMac
                      ? Icons.ios_share
                      : (isMobileShare
                          ? Icons.share_outlined
                          : Icons.copy_all_outlined),
                  size: 15,
                ),
                label: Text(useNativeShare ? 'Share' : 'Copy Summary'),
                visualDensity: VisualDensity.compact,
                materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                onPressed: () => widget.onShareTaxon(btnContext, details),
              ),
            ),
            if (widget.onExportPdf != null)
              Builder(
                builder: (btnContext) => ActionChip(
                  key: const ValueKey('inspector_export_pdf_chip'),
                  tooltip: isDesktopPlatform
                      ? 'Export cladogram as PDF (${formatPlatformShortcut('E', primary: true)})'
                      : 'Export cladogram as PDF',
                  avatar: const Icon(Icons.picture_as_pdf_outlined, size: 15),
                  label: const Text('Export PDF'),
                  visualDensity: VisualDensity.compact,
                  materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  onPressed: () => widget.onExportPdf!(btnContext, selected),
                ),
              ),
          ],
        ),
      ],
    );
  }

  Widget _buildLineageSection(
    BuildContext context,
    ThemeData theme,
    List<TaxonNode> lineage,
  ) {
    final canExpand = lineage.length > 3;
    final showDesktopNudge = !widget.isCompact && lineage.length > 4;
    final isMac = isMacOSPlatform;

    Widget buildCompactStrip() {
      final strip = ScrollConfiguration(
        behavior: ScrollConfiguration.of(context).copyWith(
          scrollbars: false,
          dragDevices: const {
            PointerDeviceKind.touch,
            PointerDeviceKind.mouse,
            PointerDeviceKind.trackpad,
            PointerDeviceKind.stylus,
          },
        ),
        child: Scrollbar(
          controller: _lineageScrollController,
          thumbVisibility: !widget.isCompact && !isMac,
          child: SingleChildScrollView(
            key: const ValueKey('inspector_lineage_strip'),
            controller: _lineageScrollController,
            scrollDirection: Axis.horizontal,
            reverse: true,
            padding: EdgeInsets.only(bottom: widget.isCompact ? 0 : 10),
            child: Row(
              children: [
                for (int i = 0; i < lineage.length; i++) ...[
                  if (i > 0)
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 2),
                      child: Icon(
                        Icons.chevron_right,
                        size: 16,
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  if (i == lineage.length - 1)
                    _wrapTaxonContextTarget(
                      context: context,
                      node: lineage[i],
                      child: Chip(
                        label: Text(
                          lineage[i].scientificName,
                          style: TextStyle(
                            fontWeight: FontWeight.w600,
                            fontStyle:
                                isItalicizedBiologicalRank(lineage[i].rank)
                                    ? FontStyle.italic
                                    : FontStyle.normal,
                          ),
                        ),
                        visualDensity: VisualDensity.compact,
                        materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      ),
                    )
                  else
                    _wrapTaxonContextTarget(
                      context: context,
                      node: lineage[i],
                      child: ActionChip(
                        label: Text(
                          lineage[i].scientificName,
                          style: TextStyle(
                            fontStyle:
                                isItalicizedBiologicalRank(lineage[i].rank)
                                    ? FontStyle.italic
                                    : FontStyle.normal,
                          ),
                        ),
                        visualDensity: VisualDensity.compact,
                        materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        onPressed: () {
                          if (_consumeSuppressedTaxonTap()) return;
                          widget.onSelectTaxon(lineage[i].taxId);
                        },
                      ),
                    ),
                ],
              ],
            ),
          ),
        ),
      );

      if (!showDesktopNudge) return strip;
      return Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          IconButton(
            tooltip: 'Scroll lineage toward root',
            visualDensity: VisualDensity.compact,
            icon: const Icon(Icons.chevron_left, size: 18),
            onPressed: () => _nudgeLineage(180),
          ),
          Expanded(child: strip),
          IconButton(
            tooltip: 'Scroll lineage toward taxon',
            visualDensity: VisualDensity.compact,
            icon: const Icon(Icons.chevron_right, size: 18),
            onPressed: () => _nudgeLineage(-180),
          ),
        ],
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                'Lineage (${lineage.length})',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.titleSmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ),
            if (canExpand)
              TextButton.icon(
                key: const ValueKey('inspector_lineage_toggle'),
                style: TextButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                ),
                onPressed: () =>
                    setState(() => _lineageExpanded = !_lineageExpanded),
                icon: Icon(
                  _lineageExpanded ? Icons.unfold_less : Icons.unfold_more,
                  size: 16,
                ),
                label: Text(_lineageExpanded ? 'Compact' : 'Expand'),
              ),
          ],
        ),
        const SizedBox(height: 6),
        if (!_lineageExpanded)
          buildCompactStrip()
        else
          Card(
            margin: EdgeInsets.zero,
            color: theme.colorScheme.surfaceContainerLow,
            child: Column(
              children: [
                for (int i = 0; i < lineage.length; i++) ...[
                  if (i > 0) const Divider(height: 1),
                  _wrapTaxonContextTarget(
                    context: context,
                    node: lineage[i],
                    child: ListTile(
                      dense: true,
                      leading: SizedBox(
                        width: 88,
                        child: Text(
                          lineage[i].rank,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ),
                      title: Text(
                        lineage[i].scientificName,
                        style: TextStyle(
                          fontWeight: i == lineage.length - 1
                              ? FontWeight.w600
                              : FontWeight.normal,
                          fontStyle: isItalicizedBiologicalRank(lineage[i].rank)
                              ? FontStyle.italic
                              : FontStyle.normal,
                        ),
                      ),
                      trailing: i == lineage.length - 1
                          ? null
                          : const Icon(Icons.chevron_right, size: 16),
                      onTap: i == lineage.length - 1
                          ? null
                          : () {
                              if (_consumeSuppressedTaxonTap()) return;
                              widget.onSelectTaxon(lineage[i].taxId);
                            },
                    ),
                  ),
                ],
              ],
            ),
          ),
      ],
    );
  }

  Widget _buildNameGroup(
    BuildContext context,
    ThemeData theme,
    String nameClass,
    List<String> values,
  ) {
    final isExpanded = _expandedNameGroups.contains(nameClass);
    final isVerbose = _kVerboseNameClasses.contains(nameClass.toLowerCase());
    final visible = isExpanded || values.length <= _kInitialChipsPerGroup
        ? values
        : values.take(_kInitialChipsPerGroup).toList(growable: false);
    final hiddenCount = values.length - visible.length;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          '${_titleCase(nameClass)} (${values.length})',
          style: theme.textTheme.titleSmall?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
        const SizedBox(height: 6),
        if (isVerbose)
          Card(
            margin: EdgeInsets.zero,
            color: theme.colorScheme.surfaceContainerLow,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  for (int i = 0; i < visible.length; i++) ...[
                    if (i > 0) const Divider(height: 12),
                    Tooltip(
                      message: widget.isCompact ? 'Tap to copy' : 'Click to copy',
                      waitDuration: const Duration(milliseconds: 500),
                      child: InkWell(
                        onTap: () => _copyText(
                          context,
                          visible[i],
                          'Copied "${visible[i]}"',
                        ),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(vertical: 2),
                          child: Text(
                            visible[i],
                            style: theme.textTheme.bodyMedium,
                          ),
                        ),
                      ),
                    ),
                  ],
                  if (hiddenCount > 0 || isExpanded) ...[
                    const SizedBox(height: 6),
                    TextButton(
                      style: TextButton.styleFrom(
                        visualDensity: VisualDensity.compact,
                      ),
                      onPressed: () {
                        setState(() {
                          if (isExpanded) {
                            _expandedNameGroups.remove(nameClass);
                          } else {
                            _expandedNameGroups.add(nameClass);
                          }
                        });
                      },
                      child: Text(
                        isExpanded ? 'Show less' : 'Show all (${values.length})',
                      ),
                    ),
                  ],
                ],
              ),
            ),
          )
        else
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              for (final name in visible)
                Tooltip(
                  message: widget.isCompact ? 'Tap to copy' : 'Click to copy',
                  waitDuration: const Duration(milliseconds: 500),
                  child: ActionChip(
                    label: Text(name),
                    visualDensity: VisualDensity.compact,
                    materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    onPressed: () =>
                        _copyText(context, name, 'Copied "$name"'),
                  ),
                ),
              if (hiddenCount > 0)
                ActionChip(
                  label: Text('+$hiddenCount more'),
                  visualDensity: VisualDensity.compact,
                  materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  onPressed: () =>
                      setState(() => _expandedNameGroups.add(nameClass)),
                )
              else if (isExpanded && values.length > _kInitialChipsPerGroup)
                ActionChip(
                  label: const Text('Show less'),
                  visualDensity: VisualDensity.compact,
                  materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  onPressed: () =>
                      setState(() => _expandedNameGroups.remove(nameClass)),
                ),
            ],
          ),
      ],
    );
  }

  static String _titleCase(String s) {
    if (s.isEmpty) return s;
    return s
        .split(' ')
        .map((w) => w.isEmpty ? w : '${w[0].toUpperCase()}${w.substring(1)}')
        .join(' ');
  }
}
