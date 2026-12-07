import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../data/models.dart';
import '../state/taxonomy_controller.dart';
import '../utils/external_links.dart';
import '../utils/platform_shortcuts.dart';

const List<String> kDesktopStarterSearchExamples = [
  'Homo sapiens',
  'Escherichia coli',
  'Arabidopsis thaliana',
  'Saccharomyces cerevisiae',
];

/// Anchored desktop Search input with a floating `OverlayPortal` quick-jump
/// popover (zero layout shift). Shows Bookmarks, Recently Viewed, and starter
/// examples when empty, and keyboard-navigable results (`↑`/`↓`/`Enter`/`Esc`)
/// when typing.
class DesktopSearchFieldWithPopover extends StatefulWidget {
  const DesktopSearchFieldWithPopover({
    super.key,
    required this.controller,
    required this.searchController,
    required this.searchFocusNode,
    required this.portalController,
    required this.onRevealTaxon,
    required this.onDismissToTree,
    required this.onSecondaryTapTaxon,
    required this.onSearchGoogle,
    required this.onAskGemini,
    required this.onOpenNcbiTaxonomy,
  });

  final TaxonomyController controller;
  final TextEditingController searchController;
  final FocusNode searchFocusNode;
  final OverlayPortalController portalController;
  final void Function(int taxId, {required bool keepPopoverOpen}) onRevealTaxon;
  final VoidCallback onDismissToTree;
  final void Function(
    BuildContext context,
    TaxonNode node,
    Offset globalPosition,
  ) onSecondaryTapTaxon;
  final Future<void> Function(BuildContext context, String scientificName)
      onSearchGoogle;
  final Future<void> Function(BuildContext context, TaxonNode taxon) onAskGemini;
  final Future<void> Function(BuildContext context, int taxId)
      onOpenNcbiTaxonomy;

  @override
  State<DesktopSearchFieldWithPopover> createState() =>
      _DesktopSearchFieldWithPopoverState();
}

class _DesktopSearchFieldWithPopoverState
    extends State<DesktopSearchFieldWithPopover> {
  static const Object _tapRegionGroupId = 'desktop_search_popover_group';
  final ScrollController _resultsScrollController = ScrollController();
  int _highlightedIndex = 0;
  bool _suppressNextRowTap = false;
  bool _openingContextMenu = false;
  bool _isActive = true;
  bool _pendingScrollReset = false;

  late String _lastQuery;
  late NameFilter _lastFilter;
  late bool _lastHideNonSpecific;
  late bool _lastHideSubspecies;
  late bool _lastQueryIsEmpty;

  @override
  void initState() {
    super.initState();
    _syncTrackedControllerFields();
    widget.searchFocusNode.addListener(_onFocusChanged);
    widget.controller.addListener(_onControllerChanged);
  }

  void _syncTrackedControllerFields() {
    _lastQuery = widget.controller.query;
    _lastFilter = widget.controller.filter;
    _lastHideNonSpecific = widget.controller.hideNonSpecific;
    _lastHideSubspecies = widget.controller.hideSubspecies;
    _lastQueryIsEmpty = _lastQuery.isEmpty;
  }

  @override
  void activate() {
    super.activate();
    _isActive = true;
  }

  @override
  void deactivate() {
    _isActive = false;
    if (widget.portalController.isShowing) {
      final portal = widget.portalController;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if ((!mounted || !_isActive) && portal.isShowing) {
          portal.hide();
        }
      });
    }
    super.deactivate();
  }

  @override
  void didUpdateWidget(covariant DesktopSearchFieldWithPopover oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.searchFocusNode != widget.searchFocusNode) {
      oldWidget.searchFocusNode.removeListener(_onFocusChanged);
      widget.searchFocusNode.addListener(_onFocusChanged);
    }
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.removeListener(_onControllerChanged);
      _syncTrackedControllerFields();
      widget.controller.addListener(_onControllerChanged);
    }
  }

  @override
  void dispose() {
    widget.searchFocusNode.removeListener(_onFocusChanged);
    widget.controller.removeListener(_onControllerChanged);
    _resultsScrollController.dispose();
    super.dispose();
  }

  void _onFocusChanged() {
    if (widget.searchFocusNode.hasFocus) {
      if (!widget.portalController.isShowing) {
        widget.portalController.show();
      }
      if (mounted) setState(() {});
    } else {
      final ignoreForContextMenu = _openingContextMenu;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !_isActive) return;
        final isRouteCurrent = ModalRoute.of(context)?.isCurrent ?? true;
        if (!widget.searchFocusNode.hasFocus &&
            !ignoreForContextMenu &&
            isRouteCurrent &&
            widget.portalController.isShowing) {
          widget.portalController.hide();
        }
      });
      if (mounted) setState(() {});
    }
  }

  void _onControllerChanged() {
    final currentQuery = widget.controller.query;
    final currentFilter = widget.controller.filter;
    final currentHideNonSpecific = widget.controller.hideNonSpecific;
    final currentHideSubspecies = widget.controller.hideSubspecies;
    final queryOrFilterChanged = currentQuery != _lastQuery ||
        currentFilter != _lastFilter ||
        currentHideNonSpecific != _lastHideNonSpecific ||
        currentHideSubspecies != _lastHideSubspecies;

    _lastQuery = currentQuery;
    _lastFilter = currentFilter;
    _lastHideNonSpecific = currentHideNonSpecific;
    _lastHideSubspecies = currentHideSubspecies;

    final len = widget.controller.searchResults.length;
    if (queryOrFilterChanged) {
      _highlightedIndex = 0;
      _pendingScrollReset = true;
      if (_resultsScrollController.hasClients) {
        _resultsScrollController.jumpTo(0);
      }
    } else if (len == 0 || _highlightedIndex >= len) {
      _highlightedIndex = 0;
    }

    if (_pendingScrollReset && !widget.controller.isSearching) {
      _pendingScrollReset = false;
      if (_resultsScrollController.hasClients &&
          _resultsScrollController.offset != 0) {
        _resultsScrollController.jumpTo(0);
      }
    }

    var openedPopover = false;
    if (currentQuery.trim().isNotEmpty &&
        widget.searchFocusNode.hasFocus &&
        !widget.portalController.isShowing) {
      widget.portalController.show();
      openedPopover = true;
    }

    final queryIsEmpty = currentQuery.isEmpty;
    final queryEmptyChanged = queryIsEmpty != _lastQueryIsEmpty;
    _lastQueryIsEmpty = queryIsEmpty;

    if (!widget.portalController.isShowing &&
        !openedPopover &&
        !queryEmptyChanged) {
      return;
    }
    if (mounted) setState(() {});
  }

  void _triggerSecondaryTap(TaxonNode node, Offset globalPosition) {
    _openingContextMenu = true;
    widget.onSecondaryTapTaxon(context, node, globalPosition);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _openingContextMenu = false;
    });
  }

  double _computeResultRowExtent(BuildContext targetContext) {
    final scaled = MediaQuery.textScalerOf(targetContext).scale(58.0);
    return scaled.clamp(58.0, 96.0);
  }

  void _activateHighlighted({bool keepPopoverOpen = false}) {
    final results = widget.controller.searchResults;
    if (results.isEmpty) return;
    final idx = _highlightedIndex.clamp(0, results.length - 1);
    final selected = results[idx];
    if (!keepPopoverOpen) {
      widget.portalController.hide();
    }
    widget.onRevealTaxon(selected.taxId, keepPopoverOpen: keepPopoverOpen);
  }

  KeyEventResult _handleSearchKeyEvent(KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    final key = event.logicalKey;
    final results = widget.controller.searchResults;
    final hasQuery = widget.controller.query.trim().isNotEmpty;

    if (key == LogicalKeyboardKey.escape) {
      if (widget.portalController.isShowing) {
        widget.portalController.hide();
        widget.onDismissToTree();
        return KeyEventResult.handled;
      }
      if (hasQuery) {
        widget.searchController.clear();
        widget.controller.setQuery('');
        widget.onDismissToTree();
        return KeyEventResult.handled;
      }
      widget.onDismissToTree();
      return KeyEventResult.handled;
    }

    if (hasQuery && results.isNotEmpty) {
      final hw = HardwareKeyboard.instance;
      final hasNavModifier =
          hw.isMetaPressed || hw.isAltPressed || hw.isControlPressed;
      if (hasNavModifier) {
        return KeyEventResult.ignored;
      }
      if (key == LogicalKeyboardKey.arrowDown) {
        final justOpened = !widget.portalController.isShowing;
        if (justOpened) {
          widget.portalController.show();
        }
        setState(() {
          _highlightedIndex = (_highlightedIndex + 1) % results.length;
        });
        _scrollHighlightedIntoView(scheduleIfUnattached: justOpened);
        return KeyEventResult.handled;
      }
      if (key == LogicalKeyboardKey.arrowUp) {
        final justOpened = !widget.portalController.isShowing;
        if (justOpened) {
          widget.portalController.show();
        }
        setState(() {
          _highlightedIndex =
              (_highlightedIndex - 1 + results.length) % results.length;
        });
        _scrollHighlightedIntoView(scheduleIfUnattached: justOpened);
        return KeyEventResult.handled;
      }
      if (key == LogicalKeyboardKey.enter ||
          key == LogicalKeyboardKey.numpadEnter) {
        final keepOpen = HardwareKeyboard.instance.isShiftPressed;
        _activateHighlighted(keepPopoverOpen: keepOpen);
        return KeyEventResult.handled;
      }
    }

    return KeyEventResult.ignored;
  }

  void _scrollHighlightedIntoView({bool scheduleIfUnattached = false}) {
    if (!_resultsScrollController.hasClients) {
      if (scheduleIfUnattached) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) {
            _scrollHighlightedIntoView();
          }
        });
      }
      return;
    }
    final rowExtent = _computeResultRowExtent(context);
    final pos = _resultsScrollController.position;
    final top = _highlightedIndex * rowExtent;
    final bottom = top + rowExtent;
    if (top < pos.pixels) {
      _resultsScrollController.jumpTo(top.clamp(0.0, pos.maxScrollExtent));
    } else if (bottom > pos.pixels + pos.viewportDimension) {
      _resultsScrollController.jumpTo(
        (bottom - pos.viewportDimension).clamp(0.0, pos.maxScrollExtent),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final shortcutLabel = formatPlatformShortcut('K', primary: true);

    return OverlayPortal.overlayChildLayoutBuilder(
      controller: widget.portalController,
      overlayChildBuilder: _buildPopoverOverlay,
      child: TapRegion(
        groupId: _tapRegionGroupId,
        onTapOutside: (_) {
          if (widget.portalController.isShowing) {
            widget.portalController.hide();
          }
          if (widget.searchFocusNode.hasFocus) {
            widget.searchFocusNode.unfocus();
          }
        },
        child: Focus(
          onKeyEvent: (_, event) => _handleSearchKeyEvent(event),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 440, minWidth: 240),
            child: TextField(
              key: const ValueKey('desktop_search_field'),
              groupId: _tapRegionGroupId,
              controller: widget.searchController,
              focusNode: widget.searchFocusNode,
              onTap: () {
                if (!widget.portalController.isShowing) {
                  widget.portalController.show();
                }
              },
              onChanged: (value) {
                _highlightedIndex = 0;
                _pendingScrollReset = true;
                if (_resultsScrollController.hasClients) {
                  _resultsScrollController.jumpTo(0);
                }
                widget.controller.setQuery(value);
                if (!widget.portalController.isShowing) {
                  widget.portalController.show();
                }
              },
              decoration: InputDecoration(
                hintText: 'Search scientific name, common name, or TaxID...',
                prefixIcon: const Icon(Icons.search, size: 20),
                suffixIcon: widget.controller.query.isNotEmpty
                    ? IconButton(
                        tooltip: 'Clear search (${escapeKeyLabel()})',
                        icon: const Icon(Icons.close, size: 18),
                        onPressed: () {
                          widget.searchController.clear();
                          widget.controller.setQuery('');
                          widget.searchFocusNode.requestFocus();
                        },
                      )
                    : (!widget.searchFocusNode.hasFocus
                        ? Padding(
                            padding: const EdgeInsets.only(right: 10),
                            child: Center(
                              widthFactor: 1.0,
                              child: Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 6,
                                  vertical: 2,
                                ),
                                decoration: BoxDecoration(
                                  color: theme
                                      .colorScheme.surfaceContainerHighest,
                                  borderRadius: BorderRadius.circular(4),
                                ),
                                child: Text(
                                  shortcutLabel,
                                  style: theme.textTheme.labelSmall?.copyWith(
                                    color: theme.colorScheme.onSurfaceVariant,
                                    fontSize: 11,
                                  ),
                                ),
                              ),
                            ),
                          )
                        : null),
                isDense: true,
                border: const OutlineInputBorder(),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildPopoverOverlay(
    BuildContext overlayContext,
    OverlayChildLayoutInfo layoutInfo,
  ) {
    if (layoutInfo.childPaintTransform.determinant() == 0.0) {
      return const SizedBox.shrink();
    }

    final theme = Theme.of(overlayContext);
    final overlaySize = layoutInfo.overlaySize;
    final bottomLeft = MatrixUtils.transformPoint(
      layoutInfo.childPaintTransform,
      Offset(0, layoutInfo.childSize.height),
    );

    const horizontalMargin = 16.0;
    const verticalGap = 6.0;
    const bottomMargin = 16.0;
    final maxAllowedWidth =
        math.max(240.0, overlaySize.width - horizontalMargin * 2);
    final popoverWidth = math.min(620.0, maxAllowedWidth);
    final maxLeft =
        math.max(horizontalMargin, overlaySize.width - popoverWidth - horizontalMargin);
    final left = bottomLeft.dx.clamp(horizontalMargin, maxLeft);
    final top = bottomLeft.dy + verticalGap;
    final availableHeightBelow =
        math.max(160.0, overlaySize.height - top - bottomMargin);
    final maxHeight = math.min(
      math.min(440.0, overlaySize.height * 0.62),
      availableHeightBelow,
    );
    final hasQuery = widget.controller.query.trim().isNotEmpty;

    return Positioned(
      left: left,
      top: top,
      child: TapRegion(
        groupId: _tapRegionGroupId,
        child: FocusScope(
          canRequestFocus: false,
          child: Material(
            key: const ValueKey('desktop_search_popover'),
            elevation: 8,
            color: theme.colorScheme.surfaceContainerLow,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(12),
              side: BorderSide(
                color: theme.colorScheme.outlineVariant,
              ),
            ),
            clipBehavior: Clip.antiAlias,
            child: ConstrainedBox(
              constraints: BoxConstraints(
                maxWidth: popoverWidth,
                minWidth: math.min(400.0, popoverWidth),
                maxHeight: maxHeight,
              ),
              child: hasQuery
                  ? _buildResultsBody(overlayContext, theme)
                  : _buildEmptyQuickJumpBody(theme),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildEmptyQuickJumpBody(ThemeData theme) {
    final bookmarks = widget.controller.bookmarks;
    final recents = widget.controller.recents;

    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 14),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (bookmarks.isNotEmpty) ...[
            Text(
              'Bookmarks',
              style: theme.textTheme.labelMedium?.copyWith(
                color: theme.colorScheme.primary,
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 6),
            for (final saved in bookmarks.take(6))
              _buildSavedRow(theme, saved, isBookmark: true),
            const SizedBox(height: 12),
          ],
          if (recents.isNotEmpty) ...[
            Row(
              children: [
                Text(
                  'Recently Viewed',
                  style: theme.textTheme.labelMedium?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const Spacer(),
                TextButton(
                  style: TextButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                  ),
                  onPressed: widget.controller.clearRecents,
                  child: const Text('Clear'),
                ),
              ],
            ),
            for (final saved in recents.take(6))
              _buildSavedRow(theme, saved, isBookmark: false),
            const SizedBox(height: 12),
          ],
          Text(
            'Try Searching',
            style: theme.textTheme.labelMedium?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: [
              for (final example in kDesktopStarterSearchExamples)
                ActionChip(
                  avatar: const Icon(Icons.search, size: 15),
                  label: Text(
                    example,
                    style: const TextStyle(fontStyle: FontStyle.italic),
                  ),
                  visualDensity: VisualDensity.compact,
                  onPressed: () {
                    widget.searchController.text = example;
                    widget.searchController.selection =
                        TextSelection.collapsed(offset: example.length);
                    widget.controller.setQuery(example);
                    widget.searchFocusNode.requestFocus();
                  },
                ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildSavedRow(
    ThemeData theme,
    SavedTaxon saved, {
    required bool isBookmark,
  }) {
    final subtitleParts = <String>[
      ?saved.commonName,
      if (saved.rank != 'no rank') saved.rank,
      'TaxID: ${saved.taxId}',
    ];
    final node = TaxonNode(
      taxId: saved.taxId,
      parentTaxId: 1,
      rank: saved.rank,
      scientificName: saved.scientificName,
      childCount: 0,
    );

    return Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: (event) {
        if (isMacOSPlatform &&
            (event.buttons & kPrimaryButton) != 0 &&
            HardwareKeyboard.instance.isControlPressed) {
          _suppressNextRowTap = true;
          _triggerSecondaryTap(node, event.position);
        } else {
          _suppressNextRowTap = false;
        }
      },
      child: GestureDetector(
        onSecondaryTapDown: (details) =>
            _triggerSecondaryTap(node, details.globalPosition),
        child: ListTile(
          dense: true,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
          contentPadding:
              const EdgeInsets.symmetric(horizontal: 8, vertical: 0),
          leading: Icon(
            isBookmark ? Icons.bookmark : Icons.history,
            size: 18,
            color: isBookmark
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
          trailing: isBookmark
              ? IconButton(
                  tooltip: 'Remove bookmark',
                  visualDensity: VisualDensity.compact,
                  icon: const Icon(Icons.close, size: 16),
                  onPressed: () => widget.controller.toggleBookmark(node),
                )
              : null,
          onTap: () {
            if (_suppressNextRowTap ||
                (isMacOSPlatform &&
                    HardwareKeyboard.instance.isControlPressed)) {
              _suppressNextRowTap = false;
              return;
            }
            widget.portalController.hide();
            widget.onRevealTaxon(saved.taxId, keepPopoverOpen: false);
          },
        ),
      ),
    );
  }

  Widget _buildResultsBody(BuildContext overlayContext, ThemeData theme) {
    final persistentContext = context;
    final results = widget.controller.searchResults;
    final isMac = isMacOSPlatform;
    final rowExtent = _computeResultRowExtent(overlayContext);
    final dividerBorder = Border(
      bottom: BorderSide(
        color: theme.colorScheme.outlineVariant.withValues(alpha: 0.6),
      ),
    );

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (widget.controller.isSearching)
          const LinearProgressIndicator(minHeight: 2),
        if (results.isEmpty)
          Padding(
            padding: const EdgeInsets.all(16),
            child: Text(
              widget.controller.isSearching
                  ? 'Searching...'
                  : 'No matching taxa found.',
              style: theme.textTheme.bodyMedium?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          )
        else
          Flexible(
            child: SizedBox(
              height: results.length * rowExtent,
              child: Scrollbar(
                controller: _resultsScrollController,
                thumbVisibility: !isMac,
                child: ScrollConfiguration(
                  behavior: ScrollConfiguration.of(overlayContext).copyWith(
                    scrollbars: false,
                  ),
                  child: ListView.builder(
                    controller: _resultsScrollController,
                    itemExtent: rowExtent,
                    scrollCacheExtent: const ScrollCacheExtent.pixels(180),
                    itemCount: results.length,
                    itemBuilder: (itemContext, index) {
                      final r = results[index];
                      final isHighlighted = index == _highlightedIndex;
                      final isLast = index == results.length - 1;
                      final isMatchedScientific =
                          r.matchedName == r.scientificName;
                      final node = TaxonNode(
                        taxId: r.taxId,
                        parentTaxId: 1,
                        rank: r.rank,
                        scientificName: r.scientificName,
                        childCount: 0,
                      );

                      Widget tile = ListTile(
                        dense: true,
                        tileColor: isHighlighted
                            ? theme.colorScheme.primaryContainer
                                .withValues(alpha: 0.45)
                            : null,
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
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        trailing: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            IconButton(
                              tooltip: 'Search Google',
                              visualDensity: VisualDensity.compact,
                              icon: const Icon(Icons.travel_explore, size: 17),
                              onPressed: () => widget.onSearchGoogle(
                                persistentContext,
                                r.scientificName,
                              ),
                            ),
                            IconButton(
                              tooltip: 'Ask Gemini',
                              visualDensity: VisualDensity.compact,
                              icon: const Icon(Icons.auto_awesome, size: 17),
                              onPressed: () =>
                                  widget.onAskGemini(persistentContext, node),
                            ),
                            IconButton(
                              tooltip: 'NCBI Taxonomy',
                              visualDensity: VisualDensity.compact,
                              icon: const Icon(
                                Icons.biotech_outlined,
                                size: 17,
                              ),
                              onPressed: () => widget.onOpenNcbiTaxonomy(
                                persistentContext,
                                r.taxId,
                              ),
                            ),
                            TextButton.icon(
                              style: TextButton.styleFrom(
                                visualDensity: VisualDensity.compact,
                              ),
                              onPressed: () {
                                widget.portalController.hide();
                                widget.onRevealTaxon(
                                  r.taxId,
                                  keepPopoverOpen: false,
                                );
                              },
                              icon: const Icon(
                                Icons.account_tree_outlined,
                                size: 15,
                              ),
                              label: const Text('Reveal'),
                            ),
                          ],
                        ),
                        onTap: () {
                          if (_suppressNextRowTap ||
                              (isMacOSPlatform &&
                                  HardwareKeyboard
                                      .instance.isControlPressed)) {
                            _suppressNextRowTap = false;
                            return;
                          }
                          widget.portalController.hide();
                          widget.onRevealTaxon(
                            r.taxId,
                            keepPopoverOpen: false,
                          );
                        },
                      );

                      if (!isLast) {
                        tile = DecoratedBox(
                          position: DecorationPosition.foreground,
                          decoration: BoxDecoration(border: dividerBorder),
                          child: tile,
                        );
                      }

                      return Listener(
                        behavior: HitTestBehavior.translucent,
                        onPointerDown: (event) {
                          if (isMacOSPlatform &&
                              (event.buttons & kPrimaryButton) != 0 &&
                              HardwareKeyboard.instance.isControlPressed) {
                            _suppressNextRowTap = true;
                            _triggerSecondaryTap(node, event.position);
                          } else {
                            _suppressNextRowTap = false;
                          }
                        },
                        child: GestureDetector(
                          onSecondaryTapDown: (details) => _triggerSecondaryTap(
                            node,
                            details.globalPosition,
                          ),
                          child: tile,
                        ),
                      );
                    },
                  ),
                ),
              ),
            ),
          ),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
          decoration: BoxDecoration(
            border: Border(
              top: BorderSide(color: theme.colorScheme.outlineVariant),
            ),
          ),
          child: Text(
            isMac
                ? '↑↓ navigate · ↩ open · ⇧↩ peek · ⌃-click actions · ⎋ close'
                : '↑/↓ navigate · Enter open · Shift+Enter peek · Right-click for actions · Esc close',
            style: theme.textTheme.labelSmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ),
      ],
    );
  }
}

/// Centered desktop dialog displaying Bookmarks and Recently Viewed taxa
/// (triggered from the desktop AppBar button or `Ctrl+Shift+B` / `⌘⇧B`).
Future<void> showDesktopBookmarksDialog({
  required BuildContext context,
  required TaxonomyController controller,
  required void Function(int taxId) onRevealTaxon,
}) {
  return showDialog<void>(
    context: context,
    builder: (dialogContext) {
      return Dialog(
        clipBehavior: Clip.antiAlias,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 520, maxHeight: 580),
          child: ListenableBuilder(
            listenable: controller,
            builder: (context, _) {
              final theme = Theme.of(context);
              final bookmarks = controller.bookmarks;
              final recents = controller.recents;
              return Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(20, 14, 10, 10),
                    child: Row(
                      children: [
                        Icon(
                          Icons.bookmarks_outlined,
                          color: theme.colorScheme.primary,
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Text(
                            'Bookmarks & Recently Viewed',
                            style: theme.textTheme.titleLarge,
                          ),
                        ),
                        IconButton(
                          tooltip: 'Close (${escapeKeyLabel()})',
                          icon: const Icon(Icons.close),
                          onPressed: () => Navigator.of(dialogContext).pop(),
                        ),
                      ],
                    ),
                  ),
                  const Divider(height: 1),
                  Flexible(
                    child: SingleChildScrollView(
                      padding: const EdgeInsets.all(16),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Bookmarks (${bookmarks.length})',
                            style: theme.textTheme.titleSmall?.copyWith(
                              color: theme.colorScheme.primary,
                            ),
                          ),
                          const SizedBox(height: 8),
                          if (bookmarks.isEmpty)
                            Text(
                              'No bookmarks yet. Click the bookmark icon on any taxon or press ${formatPlatformShortcut('B', primary: true)}.',
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: theme.colorScheme.onSurfaceVariant,
                              ),
                            )
                          else
                            Card(
                              margin: EdgeInsets.zero,
                              color: theme.colorScheme.surfaceContainerLow,
                              child: Column(
                                children: [
                                  for (int i = 0; i < bookmarks.length; i++) ...[
                                    if (i > 0) const Divider(height: 1),
                                    ListTile(
                                      dense: true,
                                      leading: Icon(
                                        Icons.bookmark,
                                        size: 18,
                                        color: theme.colorScheme.primary,
                                      ),
                                      title: Text(
                                        bookmarks[i].scientificName,
                                        style: TextStyle(
                                          fontWeight: FontWeight.w600,
                                          fontStyle: isItalicizedBiologicalRank(
                                            bookmarks[i].rank,
                                          )
                                              ? FontStyle.italic
                                              : FontStyle.normal,
                                        ),
                                      ),
                                      subtitle: Text(
                                        [
                                          ?bookmarks[i].commonName,
                                          if (bookmarks[i].rank != 'no rank')
                                            bookmarks[i].rank,
                                          'TaxID: ${bookmarks[i].taxId}',
                                        ].join(' • '),
                                      ),
                                      trailing: IconButton(
                                        tooltip: 'Remove bookmark',
                                        icon: const Icon(Icons.close, size: 16),
                                        onPressed: () =>
                                            controller.toggleBookmark(
                                          TaxonNode(
                                            taxId: bookmarks[i].taxId,
                                            parentTaxId: 1,
                                            rank: bookmarks[i].rank,
                                            scientificName:
                                                bookmarks[i].scientificName,
                                            childCount: 0,
                                          ),
                                        ),
                                      ),
                                      onTap: () {
                                        Navigator.of(dialogContext).pop();
                                        onRevealTaxon(bookmarks[i].taxId);
                                      },
                                    ),
                                  ],
                                ],
                              ),
                            ),
                          const SizedBox(height: 18),
                          Row(
                            children: [
                              Text(
                                'Recently Viewed (${recents.length})',
                                style: theme.textTheme.titleSmall?.copyWith(
                                  color: theme.colorScheme.onSurfaceVariant,
                                ),
                              ),
                              const Spacer(),
                              if (recents.isNotEmpty)
                                TextButton(
                                  onPressed: controller.clearRecents,
                                  child: const Text('Clear'),
                                ),
                            ],
                          ),
                          const SizedBox(height: 6),
                          if (recents.isEmpty)
                            Text(
                              'Taxa you inspect will appear here.',
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: theme.colorScheme.onSurfaceVariant,
                              ),
                            )
                          else
                            Card(
                              margin: EdgeInsets.zero,
                              color: theme.colorScheme.surfaceContainerLow,
                              child: Column(
                                children: [
                                  for (int i = 0; i < recents.length; i++) ...[
                                    if (i > 0) const Divider(height: 1),
                                    ListTile(
                                      dense: true,
                                      leading: Icon(
                                        Icons.history,
                                        size: 18,
                                        color:
                                            theme.colorScheme.onSurfaceVariant,
                                      ),
                                      title: Text(
                                        recents[i].scientificName,
                                        style: TextStyle(
                                          fontWeight: FontWeight.w600,
                                          fontStyle: isItalicizedBiologicalRank(
                                            recents[i].rank,
                                          )
                                              ? FontStyle.italic
                                              : FontStyle.normal,
                                        ),
                                      ),
                                      subtitle: Text(
                                        [
                                          ?recents[i].commonName,
                                          if (recents[i].rank != 'no rank')
                                            recents[i].rank,
                                          'TaxID: ${recents[i].taxId}',
                                        ].join(' • '),
                                      ),
                                      onTap: () {
                                        Navigator.of(dialogContext).pop();
                                        onRevealTaxon(recents[i].taxId);
                                      },
                                    ),
                                  ],
                                ],
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),
                ],
              );
            },
          ),
        ),
      );
    },
  );
}
