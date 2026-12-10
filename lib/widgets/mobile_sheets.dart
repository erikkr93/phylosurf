import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../data/models.dart';
import '../services/kitten_model_manager.dart';
import '../services/kitten_taxon_speech_service.dart';
import '../services/macos_platform_bridge.dart';
import '../services/taxon_speech_service.dart';
import '../state/taxonomy_controller.dart';
import '../utils/clipboard_helper.dart';
import '../utils/external_links.dart';
import '../utils/platform_shortcuts.dart';

/// Displays global taxonomy and search filter controls in a Material 3 bottom
/// sheet, accessible from both Tree and Search tabs on mobile.
Future<void> showFilterSheet({
  required BuildContext context,
  required TaxonomyController controller,
}) {
  return showModalBottomSheet<void>(
    context: context,
    useSafeArea: true,
    showDragHandle: true,
    isScrollControlled: true,
    builder: (sheetContext) {
      return ListenableBuilder(
        listenable: controller,
        builder: (context, _) {
          final theme = Theme.of(context);
          final bottomInset = MediaQuery.viewPaddingOf(context).bottom;
          return SingleChildScrollView(
            padding: EdgeInsets.fromLTRB(16, 0, 16, bottomInset + 20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Taxonomy & Search Filters',
                  style: theme.textTheme.titleLarge,
                ),
                const SizedBox(height: 12),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Hide non-specific taxa'),
                  subtitle: const Text(
                    'Hide Candidatus, sp., incertae sedis, unclassified, '
                    'uncultured, environmental samples, and metagenomes.',
                  ),
                  value: controller.hideNonSpecific,
                  onChanged: controller.setHideNonSpecific,
                ),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Hide subspecies & strains'),
                  subtitle: const Text(
                    'Hide everything below species level in tree, search, '
                    'and inspector.',
                  ),
                  value: controller.hideSubspecies,
                  onChanged: controller.setHideSubspecies,
                ),
                const SizedBox(height: 8),
                Text(
                  'Search Name Scope',
                  style: theme.textTheme.titleSmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 8),
                SizedBox(
                  width: double.infinity,
                  child: SegmentedButton<NameFilter>(
                    segments: const [
                      ButtonSegment(value: NameFilter.all, label: Text('All')),
                      ButtonSegment(
                        value: NameFilter.scientific,
                        label: Text('Scientific'),
                      ),
                      ButtonSegment(
                        value: NameFilter.common,
                        label: Text('Common'),
                      ),
                    ],
                    selected: {controller.filter},
                    onSelectionChanged: (sel) => controller.setFilter(sel.first),
                  ),
                ),
              ],
            ),
          );
        },
      );
    },
  );
}

/// Displays Database & Neural Voice settings adaptively:
/// - On desktop (`isDesktop: true`): centered Material 3 `Dialog`.
/// - On mobile (`isDesktop: false`): swipeable `ModalBottomSheet`.
Future<void> showDatabaseAndVoiceSheet({
  required BuildContext context,
  required TaxonomyController controller,
  required TaxonSpeechService speechService,
  required Future<void> Function({bool force, bool? compactImport}) onRunDbSync,
  bool isDesktop = false,
}) {
  if (isDesktop) {
    return showDialog<void>(
      context: context,
      builder: (dialogContext) {
        final theme = Theme.of(dialogContext);
        return Dialog(
          key: const ValueKey('desktop_settings_dialog'),
          clipBehavior: Clip.antiAlias,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 560, maxHeight: 680),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 14, 10, 10),
                  child: Row(
                    children: [
                      Icon(
                        Icons.settings_outlined,
                        color: theme.colorScheme.primary,
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          isMacOSPlatform
                              ? 'Settings'
                              : 'Database & Voice Settings',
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
                  child: _DatabaseAndVoiceSheetBody(
                    controller: controller,
                    speechService: speechService,
                    onRunDbSync: onRunDbSync,
                    isDesktop: true,
                    showHeaderTitle: false,
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  return showModalBottomSheet<void>(
    context: context,
    useSafeArea: true,
    showDragHandle: true,
    isScrollControlled: true,
    builder: (sheetContext) {
      return _DatabaseAndVoiceSheetBody(
        controller: controller,
        speechService: speechService,
        onRunDbSync: onRunDbSync,
        isDesktop: false,
        showHeaderTitle: true,
      );
    },
  );
}

class _DatabaseAndVoiceSheetBody extends StatefulWidget {
  const _DatabaseAndVoiceSheetBody({
    required this.controller,
    required this.speechService,
    required this.onRunDbSync,
    required this.isDesktop,
    required this.showHeaderTitle,
  });

  final TaxonomyController controller;
  final TaxonSpeechService speechService;
  final Future<void> Function({bool force, bool? compactImport}) onRunDbSync;
  final bool isDesktop;
  final bool showHeaderTitle;

  @override
  State<_DatabaseAndVoiceSheetBody> createState() =>
      _DatabaseAndVoiceSheetBodyState();
}

class _DatabaseAndVoiceSheetBodyState
    extends State<_DatabaseAndVoiceSheetBody> {
  static const Set<String> _kSupportedVoiceSegmentIds = {
    'kitten-nano-en-v0_8-fp32',
    'kitten-nano-en-v0_8-int8',
  };

  late Listenable _mergedListenable;
  int? _voiceCacheBytes;
  bool _loadingVoiceSize = false;
  bool _busyVoiceAction = false;
  bool _copiedDbPath = false;
  Timer? _copiedDbPathTimer;

  @override
  void initState() {
    super.initState();
    _mergedListenable = Listenable.merge([
      widget.controller,
      widget.speechService,
    ]);
    unawaited(_refreshVoiceCacheSize());
  }

  @override
  void didUpdateWidget(covariant _DatabaseAndVoiceSheetBody oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller ||
        oldWidget.speechService != widget.speechService) {
      _mergedListenable = Listenable.merge([
        widget.controller,
        widget.speechService,
      ]);
      if (oldWidget.speechService != widget.speechService) {
        unawaited(_refreshVoiceCacheSize());
      }
    }
  }

  @override
  void dispose() {
    _copiedDbPathTimer?.cancel();
    super.dispose();
  }

  Future<void> _refreshVoiceCacheSize() async {
    if (!mounted) return;
    final speech = widget.speechService;
    if (speech is! KittenTaxonSpeechService) return;
    setState(() => _loadingVoiceSize = true);
    try {
      final bytes = await speech.getCachedModelSizeBytes();
      if (!mounted) return;
      setState(() {
        _voiceCacheBytes = bytes;
        _loadingVoiceSize = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() => _loadingVoiceSize = false);
    }
  }

  Future<void> _selectVoiceModel(KittenModelSpec spec) async {
    if (!mounted) return;
    final speech = widget.speechService;
    if (speech is! KittenTaxonSpeechService) return;
    setState(() => _busyVoiceAction = true);
    try {
      await speech.switchModelSpec(spec);
      if (!mounted) return;
      widget.controller.setPreferredVoiceModelId(spec.id);
    } catch (e) {
      if (mounted) {
        final messenger = ScaffoldMessenger.maybeOf(context);
        if (messenger != null && messenger.mounted) {
          messenger
            ..hideCurrentSnackBar()
            ..showSnackBar(
              SnackBar(content: Text('Could not switch voice model: $e')),
            );
        }
      }
    } finally {
      if (mounted) {
        await _refreshVoiceCacheSize();
        if (mounted) {
          setState(() => _busyVoiceAction = false);
        }
      }
    }
  }

  Future<void> _clearVoiceCache() async {
    if (!mounted) return;
    final speech = widget.speechService;
    if (speech is! KittenTaxonSpeechService) return;
    setState(() => _busyVoiceAction = true);
    try {
      await speech.clearCachedModel();
      if (!mounted) return;
    } catch (e) {
      if (mounted) {
        final messenger = ScaffoldMessenger.maybeOf(context);
        if (messenger != null && messenger.mounted) {
          messenger
            ..hideCurrentSnackBar()
            ..showSnackBar(
              SnackBar(content: Text('Could not clear voice cache: $e')),
            );
        }
      }
    } finally {
      if (mounted) {
        await _refreshVoiceCacheSize();
        if (mounted) {
          setState(() => _busyVoiceAction = false);
        }
      }
    }
  }

  Future<void> _handleTestVoice() async {
    if (!mounted) return;
    final speech = widget.speechService;
    if (speech.isSpeaking || speech.isPreparing) {
      await speech.stop();
      if (!mounted) return;
      await _refreshVoiceCacheSize();
      return;
    }

    Object? thrownError;
    try {
      await speech.speakScientificName('Homo sapiens');
    } catch (e) {
      thrownError = e;
    }
    if (!mounted) return;
    await _refreshVoiceCacheSize();
    if (!mounted) return;

    final lastErr = speech.lastError;
    final errorMsg = thrownError != null
        ? '$thrownError'
        : (lastErr != null && lastErr.isNotEmpty ? lastErr : null);
    if (errorMsg != null) {
      final messenger = ScaffoldMessenger.maybeOf(context);
      if (messenger != null && messenger.mounted) {
        messenger
          ..hideCurrentSnackBar()
          ..showSnackBar(
            SnackBar(content: Text('Could not play test voice: $errorMsg')),
          );
      }
    }
  }

  Future<void> _confirmAndRebuildDb(
    BuildContext context, {
    required bool targetCompact,
  }) async {
    final label = targetCompact ? 'Compact' : 'Full';
    final estStorage = targetCompact ? '~150 MB' : '~450 MB';
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (confirmContext) => AlertDialog(
        title: Text('Rebuild as $label Database?'),
        content: Text(
          'This will download new_taxdump.tar.gz (~70 MB) from NCBI and '
          'rebuild your local SQLite index ($estStorage disk space). '
          'Your bookmarks and preferences will be preserved.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(confirmContext).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(confirmContext).pop(true),
            child: Text('Rebuild $label DB'),
          ),
        ],
      ),
    );
    if (confirmed == true && context.mounted) {
      Navigator.of(context).pop();
      widget.onRunDbSync(force: true, compactImport: targetCompact);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final bottomInset =
        widget.isDesktop ? 0.0 : MediaQuery.viewPaddingOf(context).bottom;
    final speech = widget.speechService;
    final kittenSpeech =
        speech is KittenTaxonSpeechService ? speech : null;

    return ListenableBuilder(
      listenable: _mergedListenable,
      builder: (context, _) {
        final status = widget.controller.status;
        final isCompactDb = widget.controller.isCompactDatabase;
        final dbSizeLabel = _formatBytes(status?.dbSizeBytes);
        final updatedLabel = status?.updatedAt != null
            ? status!.updatedAt!.toLocal().toString().split('.').first
            : 'Unknown';
        final dbPath = status?.dbPath ?? '';

        return SingleChildScrollView(
          padding: EdgeInsets.fromLTRB(
            widget.isDesktop ? 20 : 16,
            widget.showHeaderTitle ? 0 : 16,
            widget.isDesktop ? 20 : 16,
            bottomInset + 20,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (widget.showHeaderTitle) ...[
                Text(
                  widget.isDesktop && isMacOSPlatform
                      ? 'Settings'
                      : (widget.isDesktop
                          ? 'Database & Voice Settings'
                          : 'Database & Voice'),
                  style: theme.textTheme.titleLarge,
                ),
                const SizedBox(height: 16),
              ],
              Text(
                'NCBI Taxonomy Database',
                style: theme.textTheme.titleSmall?.copyWith(
                  color: theme.colorScheme.primary,
                ),
              ),
              const SizedBox(height: 8),
              Card(
                margin: EdgeInsets.zero,
                color: theme.colorScheme.surfaceContainerLow,
                child: Padding(
                  padding: const EdgeInsets.all(14),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      _InfoRow(
                        label: 'Mode',
                        value: isCompactDb
                            ? (widget.isDesktop
                                ? 'Compact'
                                : 'Compact (mobile-optimized)')
                            : 'Full NCBI taxonomy',
                      ),
                      const SizedBox(height: 2),
                      Padding(
                        padding: const EdgeInsets.only(left: 108),
                        child: Text(
                          isCompactDb
                              ? 'Compact omits unnamed "sp.", uncultured & environmental leaves (~150 MB vs ~450 MB full).'
                              : 'Includes all NCBI taxa including unnamed strains & environmental samples.',
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ),
                      const SizedBox(height: 6),
                      _InfoRow(
                        label: 'Indexed Taxa',
                        value:
                            '${status?.nodeCount ?? 0} nodes · ${status?.nameCount ?? 0} names',
                      ),
                      if (dbSizeLabel != null) ...[
                        const SizedBox(height: 6),
                        _InfoRow(label: 'Disk Size', value: dbSizeLabel),
                      ],
                      const SizedBox(height: 6),
                      _InfoRow(label: 'Last Updated', value: updatedLabel),
                      if (widget.isDesktop && dbPath.isNotEmpty) ...[
                        const SizedBox(height: 6),
                        Row(
                          crossAxisAlignment: CrossAxisAlignment.center,
                          children: [
                            SizedBox(
                              width: 108,
                              child: Text(
                                'Database Path',
                                style: theme.textTheme.bodySmall?.copyWith(
                                  color: theme.colorScheme.onSurfaceVariant,
                                ),
                              ),
                            ),
                            Expanded(
                              child: SelectableText(
                                dbPath,
                                style: theme.textTheme.bodySmall?.copyWith(
                                  fontFamily: monospaceFontFamily,
                                  fontFamilyFallback:
                                      kMonospaceFontFamilyFallback,
                                ),
                              ),
                            ),
                            IconButton(
                              tooltip:
                                  _copiedDbPath ? 'Copied' : 'Copy database path',
                              visualDensity: VisualDensity.compact,
                              icon: Icon(
                                _copiedDbPath ? Icons.check : Icons.copy,
                                size: 16,
                                color: _copiedDbPath
                                    ? theme.colorScheme.primary
                                    : null,
                              ),
                              onPressed: () {
                                unawaited(
                                  copyTextWithSnackBar(
                                    context,
                                    dbPath,
                                    'Copied database path',
                                  ),
                                );
                                _copiedDbPathTimer?.cancel();
                                setState(() => _copiedDbPath = true);
                                _copiedDbPathTimer = Timer(
                                  const Duration(milliseconds: 1800),
                                  () {
                                    if (mounted) {
                                      setState(() => _copiedDbPath = false);
                                    }
                                  },
                                );
                              },
                            ),
                            if (isMacOSPlatform)
                              IconButton(
                                key: const ValueKey(
                                  'macos_reveal_db_in_finder_button',
                                ),
                                tooltip: 'Reveal in Finder',
                                visualDensity: VisualDensity.compact,
                                icon: const Icon(
                                  Icons.folder_open_outlined,
                                  size: 16,
                                ),
                                onPressed: () {
                                  unawaited(
                                    MacosPlatformBridge.revealInFinder(dbPath),
                                  );
                                },
                              ),
                          ],
                        ),
                      ],
                      const SizedBox(height: 12),
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          FilledButton.tonalIcon(
                            onPressed: widget.controller.isSyncing
                                ? null
                                : () {
                                    Navigator.of(context).pop();
                                    widget.onRunDbSync(force: false);
                                  },
                            icon: const Icon(
                              Icons.cloud_download_outlined,
                              size: 18,
                            ),
                            label: const Text('Check for Updates'),
                          ),
                          OutlinedButton.icon(
                            onPressed: widget.controller.isSyncing
                                ? null
                                : () => _confirmAndRebuildDb(
                                      context,
                                      targetCompact: !isCompactDb,
                                    ),
                            icon: const Icon(Icons.sync_rounded, size: 18),
                            label: Text(
                              isCompactDb
                                  ? 'Rebuild Full DB'
                                  : 'Rebuild Compact DB',
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
              if (widget.isDesktop) ...[
                const SizedBox(height: 20),
                Text(
                  isMacOSPlatform
                      ? 'Tree Navigation'
                      : 'Desktop Tree Navigation',
                  style: theme.textTheme.titleSmall?.copyWith(
                    color: theme.colorScheme.primary,
                  ),
                ),
                const SizedBox(height: 8),
                Card(
                  margin: EdgeInsets.zero,
                  color: theme.colorScheme.surfaceContainerLow,
                  child: Column(
                    children: [
                      SwitchListTile(
                        title: Text(
                          isMacOSPlatform
                              ? 'Click-drag to pan tree'
                              : 'Left-click drag to pan tree',
                        ),
                        subtitle: Text(
                          isMacOSPlatform
                              ? 'Grab and drag anywhere in the tree to pan in 2D. '
                                  'Two-finger trackpad panning and Space+drag always work.'
                              : 'Grab and drag anywhere in the tree to pan in 2D. '
                                  'Middle-click drag and Space+drag always work.',
                        ),
                        value: widget.controller.treeGrabPanEnabled,
                        onChanged: widget.controller.setTreeGrabPanEnabled,
                      ),
                      const Divider(height: 1),
                      SwitchListTile(
                        title: const Text(
                          'Auto-pan horizontally during keyboard nav',
                        ),
                        subtitle: const Text(
                          'Keep deep clades framed when navigating with arrow keys.',
                        ),
                        value: widget.controller.treeAutoFollowHorizontal,
                        onChanged:
                            widget.controller.setTreeAutoFollowHorizontal,
                      ),
                    ],
                  ),
                ),
              ],
              if (kittenSpeech != null) ...[
                const SizedBox(height: 20),
                Text(
                  'Neural Pronunciation (KittenTTS)',
                  style: theme.textTheme.titleSmall?.copyWith(
                    color: theme.colorScheme.primary,
                  ),
                ),
                const SizedBox(height: 8),
                Card(
                  margin: EdgeInsets.zero,
                  color: theme.colorScheme.surfaceContainerLow,
                  child: Padding(
                    padding: const EdgeInsets.all(14),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const _InfoRow(
                          label: 'Voice',
                          value: 'Voice 3 (Female) · 24 kHz',
                        ),
                        const SizedBox(height: 6),
                        _InfoRow(
                          label: 'Cached Model',
                          value: _loadingVoiceSize
                              ? 'Checking...'
                              : (_formatBytes(_voiceCacheBytes) ??
                                  'Not downloaded yet'),
                        ),
                        const SizedBox(height: 12),
                        SegmentedButton<String>(
                          emptySelectionAllowed: true,
                          segments: const [
                            ButtonSegment(
                              value: 'kitten-nano-en-v0_8-fp32',
                              label: Text('Nano fp32 (~61 MB)'),
                            ),
                            ButtonSegment(
                              value: 'kitten-nano-en-v0_8-int8',
                              label: Text('Nano int8 (~30 MB)'),
                            ),
                          ],
                          selected: {
                            if (_kSupportedVoiceSegmentIds.contains(
                              kittenSpeech.modelSpec.id,
                            ))
                              kittenSpeech.modelSpec.id,
                          },
                          onSelectionChanged: _busyVoiceAction
                              ? null
                              : (sel) {
                                  if (sel.isEmpty) return;
                                  final id = sel.first;
                                  final spec = id ==
                                          KittenModelCatalog.nanoV08Int8.id
                                      ? KittenModelCatalog.nanoV08Int8
                                      : KittenModelCatalog.nanoV08Fp32;
                                  unawaited(_selectVoiceModel(spec));
                                },
                        ),
                        const SizedBox(height: 10),
                        Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          children: [
                            OutlinedButton.icon(
                              key: const ValueKey('settings_test_voice_button'),
                              onPressed: _busyVoiceAction
                                  ? null
                                  : () => unawaited(_handleTestVoice()),
                              icon: kittenSpeech.isPreparing
                                  ? SizedBox(
                                      width: 16,
                                      height: 16,
                                      child: CircularProgressIndicator(
                                        value: kittenSpeech.preparationProgress,
                                        strokeWidth: 2,
                                      ),
                                    )
                                  : Icon(
                                      kittenSpeech.isSpeaking
                                          ? Icons.stop_circle_outlined
                                          : Icons.volume_up_outlined,
                                      size: 18,
                                    ),
                              label: Text(
                                kittenSpeech.isPreparing ||
                                        kittenSpeech.isSpeaking
                                    ? 'Stop'
                                    : 'Test Voice',
                              ),
                            ),
                            if (_voiceCacheBytes != null)
                              OutlinedButton.icon(
                                onPressed: _busyVoiceAction
                                    ? null
                                    : () => unawaited(_clearVoiceCache()),
                                icon: const Icon(
                                  Icons.delete_outline_rounded,
                                  size: 18,
                                ),
                                label: const Text('Clear Voice Cache'),
                              ),
                          ],
                        ),
                        if (kittenSpeech.isPreparing) ...[
                          const SizedBox(height: 8),
                          Text(
                            kittenSpeech.statusMessage ??
                                'Preparing natural voice...',
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: theme.colorScheme.onSurfaceVariant,
                            ),
                          ),
                          const SizedBox(height: 4),
                          LinearProgressIndicator(
                            value: kittenSpeech.preparationProgress,
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
              ],
            ],
          ),
        );
      },
    );
  }

  static String? _formatBytes(int? bytes) {
    if (bytes == null || bytes <= 0) return null;
    if (bytes >= 1024 * 1024 * 1024) {
      return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(2)} GB';
    }
    if (bytes >= 1024 * 1024) {
      return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
    }
    return '${(bytes / 1024).toStringAsFixed(0)} KB';
  }
}

class _InfoRow extends StatelessWidget {
  const _InfoRow({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          width: 108,
          child: Text(
            label,
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ),
        Expanded(
          child: Text(
            value,
            style: theme.textTheme.bodyMedium?.copyWith(
              fontWeight: FontWeight.w500,
            ),
          ),
        ),
      ],
    );
  }
}

/// Native-feeling right-click context menu for desktop Tree rows, Search rows,
/// and Inspector children/lineage rows.
Future<void> showTaxonDesktopContextMenu({
  required BuildContext context,
  required Offset globalPosition,
  required TaxonNode taxon,
  required bool isBookmarked,
  required VoidCallback onPronounce,
  required VoidCallback onToggleBookmark,
  required VoidCallback onSearchGoogle,
  required VoidCallback onAskGemini,
  required VoidCallback onOpenNcbiTaxonomy,
  VoidCallback? onFocusClade,
  VoidCallback? onCollapseSubtree,
  VoidCallback? onCollapseSiblings,
  VoidCallback? onLocateInTree,
  VoidCallback? onExportPdf,
  String? lineageText,
}) async {
  final overlay =
      Overlay.of(context).context.findRenderObject() as RenderBox?;
  if (overlay == null) return;

  final theme = Theme.of(context);
  final isMac = isMacOSPlatform;
  final position = RelativeRect.fromRect(
    Rect.fromLTWH(globalPosition.dx, globalPosition.dy, 1, 1),
    Offset.zero & overlay.size,
  );

  const itemHeight = 34.0;
  const dividerHeight = 8.0;

  final items = <PopupMenuEntry<String>>[
    if (onFocusClade != null)
      PopupMenuItem<String>(
        height: itemHeight,
        value: 'focus_clade',
        child: _ContextMenuItemRow(
          icon: Icons.center_focus_strong_outlined,
          label: 'Focus on this clade',
          shortcut: formatPlatformShortcut('Enter', primary: true),
        ),
      ),
    if (onCollapseSubtree != null)
      PopupMenuItem<String>(
        height: itemHeight,
        value: 'collapse_subtree',
        child: _ContextMenuItemRow(
          icon: Icons.unfold_less_rounded,
          label: 'Collapse subtree',
          shortcut: formatPlatformShortcut('Left', shift: true),
        ),
      ),
    if (onCollapseSiblings != null)
      PopupMenuItem<String>(
        height: itemHeight,
        value: 'collapse_siblings',
        child: _ContextMenuItemRow(
          icon: Icons.compress_rounded,
          label: 'Collapse other branches',
          shortcut: formatPlatformShortcut('Left', alt: true, shift: true),
        ),
      ),
    if (onLocateInTree != null)
      PopupMenuItem<String>(
        height: itemHeight,
        value: 'locate',
        child: _ContextMenuItemRow(
          icon: Icons.account_tree_outlined,
          label: 'Locate in tree',
          shortcut: formatPlatformShortcut('L', primary: true),
        ),
      ),
    if (onExportPdf != null)
      PopupMenuItem<String>(
        height: itemHeight,
        value: 'export_pdf',
        child: _ContextMenuItemRow(
          icon: Icons.picture_as_pdf_outlined,
          label: 'Export cladogram as PDF…',
          shortcut: formatPlatformShortcut('E', primary: true),
        ),
      ),
    if (onFocusClade != null ||
        onCollapseSubtree != null ||
        onCollapseSiblings != null ||
        onLocateInTree != null ||
        onExportPdf != null)
      const PopupMenuDivider(height: dividerHeight),
    PopupMenuItem<String>(
      height: itemHeight,
      value: 'pronounce',
      child: _ContextMenuItemRow(
        icon: Icons.volume_up_outlined,
        label: 'Pronounce scientific name',
        shortcut: isMac
            ? formatPlatformShortcut('P', primary: true, shift: true)
            : 'P',
      ),
    ),
    PopupMenuItem<String>(
      height: itemHeight,
      value: 'bookmark',
      child: _ContextMenuItemRow(
        icon: isBookmarked ? Icons.bookmark : Icons.bookmark_border,
        label: isBookmarked ? 'Remove bookmark' : 'Bookmark taxon',
        shortcut: formatPlatformShortcut('B', primary: true),
      ),
    ),
    const PopupMenuDivider(height: dividerHeight),
    PopupMenuItem<String>(
      height: itemHeight,
      value: 'copy_name',
      child: _ContextMenuItemRow(
        icon: Icons.copy,
        label: 'Copy scientific name',
        shortcut: formatPlatformShortcut('C', primary: true, shift: true),
      ),
    ),
    PopupMenuItem<String>(
      height: itemHeight,
      value: 'copy_taxid',
      child: _ContextMenuItemRow(
        icon: Icons.tag,
        label: 'Copy TaxID',
        shortcut: formatPlatformShortcut('I', primary: true, shift: true),
      ),
    ),
    if (lineageText != null && lineageText.isNotEmpty)
      PopupMenuItem<String>(
        height: itemHeight,
        value: 'copy_lineage',
        child: _ContextMenuItemRow(
          icon: Icons.account_tree_outlined,
          label: 'Copy Full Lineage',
          shortcut: formatPlatformShortcut('L', primary: true, shift: true),
        ),
      ),
    const PopupMenuDivider(height: dividerHeight),
    const PopupMenuItem<String>(
      height: itemHeight,
      value: 'google',
      child: _ContextMenuItemRow(
        icon: Icons.travel_explore,
        label: 'Search Google',
      ),
    ),
    const PopupMenuItem<String>(
      height: itemHeight,
      value: 'gemini',
      child: _ContextMenuItemRow(
        icon: Icons.auto_awesome,
        label: 'Ask Gemini',
      ),
    ),
    const PopupMenuItem<String>(
      height: itemHeight,
      value: 'ncbi',
      child: _ContextMenuItemRow(
        icon: Icons.biotech_outlined,
        label: 'Open NCBI Taxonomy',
      ),
    ),
  ];

  final choice = await showMenu<String>(
    context: context,
    position: position,
    shape: RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(10),
      side: BorderSide(color: theme.colorScheme.outlineVariant),
    ),
    constraints: const BoxConstraints(minWidth: 230, maxWidth: 360),
    items: items,
  );
  if (choice == null || !context.mounted) return;

  switch (choice) {
    case 'focus_clade':
      onFocusClade?.call();
    case 'collapse_subtree':
      onCollapseSubtree?.call();
    case 'collapse_siblings':
      onCollapseSiblings?.call();
    case 'locate':
      onLocateInTree?.call();
    case 'export_pdf':
      onExportPdf?.call();
    case 'pronounce':
      onPronounce();
    case 'bookmark':
      onToggleBookmark();
    case 'copy_name':
      await copyTextWithSnackBar(
        context,
        taxon.scientificName,
        'Copied "${taxon.scientificName}"',
      );
    case 'copy_taxid':
      await copyTextWithSnackBar(
        context,
        '${taxon.taxId}',
        'Copied TaxID ${taxon.taxId}',
      );
    case 'copy_lineage':
      if (lineageText != null) {
        await copyTextWithSnackBar(
          context,
          lineageText,
          'Copied full lineage',
        );
      }
    case 'google':
      onSearchGoogle();
    case 'gemini':
      onAskGemini();
    case 'ncbi':
      onOpenNcbiTaxonomy();
  }
}

class _ContextMenuItemRow extends StatelessWidget {
  const _ContextMenuItemRow({
    required this.icon,
    required this.label,
    this.shortcut,
  });

  final IconData icon;
  final String label;
  final String? shortcut;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Row(
      children: [
        Icon(icon, size: 17),
        const SizedBox(width: 10),
        Expanded(
          child: Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ),
        if (shortcut != null && shortcut!.isNotEmpty) ...[
          const SizedBox(width: 12),
          Text(
            shortcut!,
            maxLines: 1,
            softWrap: false,
            style: theme.textTheme.labelSmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ],
      ],
    );
  }
}

/// Long-press / overflow quick-action sheet for any taxon row on mobile.
Future<void> showTaxonQuickActionsSheet({
  required BuildContext context,
  required TaxonNode taxon,
  required bool isBookmarked,
  required VoidCallback onInspect,
  required VoidCallback onPronounce,
  required VoidCallback onToggleBookmark,
  required VoidCallback onSearchGoogle,
  required VoidCallback onAskGemini,
  required VoidCallback onOpenNcbiTaxonomy,
  VoidCallback? onLocateInTree,
  VoidCallback? onExportPdf,
}) {
  return showModalBottomSheet<void>(
    context: context,
    useSafeArea: true,
    showDragHandle: true,
    builder: (sheetContext) {
      final theme = Theme.of(sheetContext);
      final bottomInset = MediaQuery.viewPaddingOf(sheetContext).bottom;
      return SingleChildScrollView(
        padding: EdgeInsets.only(bottom: bottomInset + 12),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    taxon.scientificName,
                    style: theme.textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w600,
                      fontStyle: isItalicizedBiologicalRank(taxon.rank)
                          ? FontStyle.italic
                          : FontStyle.normal,
                    ),
                  ),
                  Text(
                    'TaxID: ${taxon.taxId} • ${taxon.rank}',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
            const Divider(height: 1),
            ListTile(
              leading: const Icon(Icons.info_outline),
              title: const Text('Inspect taxon'),
              onTap: () {
                Navigator.of(sheetContext).pop();
                onInspect();
              },
            ),
            ListTile(
              leading: const Icon(Icons.volume_up_outlined),
              title: const Text('Pronounce scientific name'),
              onTap: () {
                Navigator.of(sheetContext).pop();
                onPronounce();
              },
            ),
            if (onLocateInTree != null)
              ListTile(
                leading: const Icon(Icons.account_tree_outlined),
                title: const Text('Locate in tree'),
                onTap: () {
                  Navigator.of(sheetContext).pop();
                  onLocateInTree();
                },
              ),
            if (onExportPdf != null)
              ListTile(
                leading: const Icon(Icons.picture_as_pdf_outlined),
                title: const Text('Export cladogram (PDF / SVG)'),
                onTap: () {
                  Navigator.of(sheetContext).pop();
                  onExportPdf();
                },
              ),
            ListTile(
              leading: Icon(
                isBookmarked ? Icons.bookmark : Icons.bookmark_border,
              ),
              title: Text(isBookmarked ? 'Remove bookmark' : 'Bookmark taxon'),
              onTap: () {
                Navigator.of(sheetContext).pop();
                HapticFeedback.selectionClick();
                onToggleBookmark();
              },
            ),
            ListTile(
              leading: const Icon(Icons.copy),
              title: const Text('Copy scientific name'),
              onTap: () {
                Navigator.of(sheetContext).pop();
                unawaited(
                  copyTextWithSnackBar(
                    context,
                    taxon.scientificName,
                    'Copied "${taxon.scientificName}"',
                    haptic: true,
                  ),
                );
              },
            ),
            ListTile(
              leading: const Icon(Icons.tag),
              title: const Text('Copy TaxID'),
              onTap: () {
                Navigator.of(sheetContext).pop();
                unawaited(
                  copyTextWithSnackBar(
                    context,
                    '${taxon.taxId}',
                    'Copied TaxID ${taxon.taxId}',
                    haptic: true,
                  ),
                );
              },
            ),
            const Divider(height: 1),
            ListTile(
              leading: const Icon(Icons.travel_explore),
              title: const Text('Search Google'),
              onTap: () {
                Navigator.of(sheetContext).pop();
                onSearchGoogle();
              },
            ),
            ListTile(
              leading: const Icon(Icons.auto_awesome),
              title: const Text('Ask Gemini'),
              onTap: () {
                Navigator.of(sheetContext).pop();
                onAskGemini();
              },
            ),
            ListTile(
              leading: const Icon(Icons.biotech_outlined),
              title: const Text('Open NCBI Taxonomy'),
              onTap: () {
                Navigator.of(sheetContext).pop();
                onOpenNcbiTaxonomy();
              },
            ),
          ],
        ),
      );
    },
  );
}
