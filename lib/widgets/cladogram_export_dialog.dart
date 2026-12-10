import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../data/models.dart';
import '../export/cladogram_export_worker.dart';
import '../export/cladogram_models.dart';
import '../export/cladogram_pdf_renderer.dart';
import '../services/cladogram_export_platform.dart';
import '../state/taxonomy_controller.dart';
import 'cladogram_preview_painter.dart';

typedef SavePdfPathPicker = Future<String?> Function({
  required String suggestedName,
  required String title,
});

typedef PdfFileOpener = Future<bool> Function(String path);

typedef ExportFileSharer = Future<bool> Function({
  required String sourcePath,
  required String fileName,
  required CladogramExportFormat format,
  String? subject,
});

typedef ContentUriCopier = Future<bool> Function({
  required String sourcePath,
  required String targetUri,
});

/// Opens the Cladogram PDF / SVG Export dialog for [rootTaxon] and returns the
/// [CladogramPdfExportResult] if a file was exported, or `null` if cancelled.
Future<CladogramPdfExportResult?> showCladogramExportDialog({
  required BuildContext context,
  required TaxonomyController controller,
  required TaxonNode rootTaxon,
  SavePdfPathPicker? pickSavePath,
  SavePdfPathPicker? pickSaveSvgPath,
  PdfFileOpener? openFile,
  ExportFileSharer? shareFile,
  ContentUriCopier? copyToContentUri,
}) {
  return showDialog<CladogramPdfExportResult>(
    context: context,
    barrierDismissible: false,
    builder: (dialogContext) {
      return CladogramExportDialog(
        controller: controller,
        rootTaxon: rootTaxon,
        pickSavePath: pickSavePath,
        pickSaveSvgPath: pickSaveSvgPath,
        openFile: openFile,
        shareFile: shareFile,
        copyToContentUri: copyToContentUri,
      );
    },
  );
}

class CladogramExportDialog extends StatefulWidget {
  const CladogramExportDialog({
    super.key,
    required this.controller,
    required this.rootTaxon,
    this.pickSavePath,
    this.pickSaveSvgPath,
    this.openFile,
    this.shareFile,
    this.copyToContentUri,
  });

  final TaxonomyController controller;
  final TaxonNode rootTaxon;
  final SavePdfPathPicker? pickSavePath;
  final SavePdfPathPicker? pickSaveSvgPath;
  final PdfFileOpener? openFile;
  final ExportFileSharer? shareFile;
  final ContentUriCopier? copyToContentUri;

  @override
  State<CladogramExportDialog> createState() => _CladogramExportDialogState();
}

class _CladogramExportDialogState extends State<CladogramExportDialog> {
  static CladogramFontBundle? _cachedFontBundle;

  static Future<CladogramFontBundle?> _ensureBundledFonts() {
    final cached = _cachedFontBundle;
    if (cached != null) {
      return Future<CladogramFontBundle?>.value(cached);
    }
    return _loadBundledFonts();
  }

  static Future<CladogramFontBundle?> _loadBundledFonts() async {
    try {
      final loaded = await Future.wait([
        rootBundle.load('assets/fonts/Roboto-Regular.ttf'),
        rootBundle.load('assets/fonts/Roboto-Italic.ttf'),
        rootBundle.load('assets/fonts/Roboto-Bold.ttf'),
        rootBundle.load('assets/fonts/Roboto-BoldItalic.ttf'),
      ]);
      final bundle = CladogramFontBundle(
        regular: loaded[0].buffer.asUint8List(),
        italic: loaded[1].buffer.asUint8List(),
        bold: loaded[2].buffer.asUint8List(),
        boldItalic: loaded[3].buffer.asUint8List(),
      );
      _cachedFontBundle = bundle;
      return bundle;
    } catch (_) {
      return null;
    }
  }

  late final int _rootRankOrder;
  CladogramExportWorker? _worker;
  Future<CladogramExportWorker>? _workerFuture;
  late CladogramExportConfig _config;

  final TransformationController _previewTransformController =
      TransformationController();

  Timer? _debounceTimer;
  int _previewSeq = 0;
  CladogramScene? _scene;
  Size _lastViewportSize = Size.zero;
  bool _isComputingPreview = false;
  bool _isPickingPath = false;
  bool _isExporting = false;
  bool _livePreviewEnabled = true;
  bool _openAfterExport = true;
  bool _disposed = false;
  bool _keepAwakeHeld = false;
  int _mobileSectionIndex = 0;
  bool _mobilePreviewExpanded = false;
  String? _errorMessage;

  bool get _isBusy => _isExporting || _isPickingPath;

  @override
  void initState() {
    super.initState();
    _rootRankOrder =
        widget.controller.resolveEffectiveRankOrder(widget.rootTaxon.taxId);
    final hideSubspecies = widget.controller.hideSubspecies;
    final defaultRank = defaultTargetRankForRoot(
      rootRankOrder: _rootRankOrder,
      hideSubspecies: hideSubspecies,
    );
    final updatedAt = widget.controller.status?.updatedAt;
    final dbDateLabel = updatedAt != null
        ? '${updatedAt.year.toString().padLeft(4, '0')}-'
            '${updatedAt.month.toString().padLeft(2, '0')}-'
            '${updatedAt.day.toString().padLeft(2, '0')}'
        : null;

    _config = CladogramExportConfig(
      rootTaxId: widget.rootTaxon.taxId,
      targetRank: defaultRank,
      hideNonSpecific: widget.controller.hideNonSpecific,
      hideSubspecies: hideSubspecies,
      maxTips: CladogramExportPlatform.isAndroid ? 1000 : 3000,
      databaseDateLabel: dbDateLabel,
    );

    unawaited(_ensureBundledFonts());

    if (_availableTargetRanks.isNotEmpty) {
      _schedulePreview(immediate: true);
    }
  }

  Future<CladogramExportWorker> _getOrCreateWorker() {
    final existing = _worker;
    if (existing != null) return Future<CladogramExportWorker>.value(existing);
    return _workerFuture ??= () async {
      final fonts = await _ensureBundledFonts();
      final dbPath = widget.controller.status?.dbPath ?? '';
      final worker = CladogramExportWorker(
        dbPath: dbPath,
        inMemoryRepository: dbPath.isEmpty ? widget.controller.repository : null,
        bundledFonts: fonts,
      );
      if (_disposed) {
        unawaited(worker.close());
      } else {
        _worker = worker;
      }
      return worker;
    }();
  }

  void _setKeepAwake(bool enabled) {
    if (enabled) {
      if (_keepAwakeHeld) return;
      _keepAwakeHeld = true;
      unawaited(CladogramExportPlatform.setKeepAwake(true));
    } else {
      if (!_keepAwakeHeld) return;
      _keepAwakeHeld = false;
      if (!widget.controller.isSyncing) {
        unawaited(CladogramExportPlatform.setKeepAwake(false));
      }
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _debounceTimer?.cancel();
    _previewTransformController.dispose();
    CladogramPreviewPainter.clearCache();
    final worker = _worker;
    if (worker != null) {
      unawaited(worker.close());
    }
    _setKeepAwake(false);
    super.dispose();
  }

  List<String> get _availableTargetRanks => availableTargetRanksBelow(
        rootRankOrder: _rootRankOrder,
        hideSubspecies: _config.hideSubspecies,
      );

  String get _noAvailableRanksMessage {
    if (_config.hideSubspecies) {
      return 'No ranks below ${formatRankDisplayName(widget.rootTaxon.rank)} '
          'are enabled. Turn off "Hide subspecies & strains" to export '
          'infraspecific ranks.';
    }
    return '${widget.rootTaxon.scientificName} '
        '(${formatRankDisplayName(widget.rootTaxon.rank)}) is already at the '
        'lowest exportable taxonomic rank.';
  }

  String _cleanError(Object e) {
    var msg = e.toString().trim();
    const prefixes = ['Bad state: ', 'StateError: ', 'Exception: '];
    var changed = true;
    while (changed) {
      changed = false;
      for (final prefix in prefixes) {
        if (msg.startsWith(prefix)) {
          msg = msg.substring(prefix.length).trimLeft();
          changed = true;
        }
      }
    }
    return msg;
  }

  void _updateConfig(
    CladogramExportConfig next, {
    bool immediate = false,
  }) {
    final wasEmpty = _availableTargetRanks.isEmpty;
    var normalized = next;
    final ranks = availableTargetRanksBelow(
      rootRankOrder: _rootRankOrder,
      hideSubspecies: normalized.hideSubspecies,
    );
    if (ranks.isNotEmpty && !ranks.contains(normalized.targetRank)) {
      normalized = normalized.copyWith(
        targetRank: defaultTargetRankForRoot(
          rootRankOrder: _rootRankOrder,
          hideSubspecies: normalized.hideSubspecies,
        ),
      );
    }

    setState(() {
      _config = normalized;
      _errorMessage = null;
      if (ranks.isEmpty) {
        _scene = null;
        _isComputingPreview = false;
        _previewSeq++;
      }
    });
    if (_livePreviewEnabled && ranks.isNotEmpty) {
      _schedulePreview(immediate: immediate || wasEmpty);
    } else {
      _debounceTimer?.cancel();
    }
  }

  void _schedulePreview({bool immediate = false}) {
    _debounceTimer?.cancel();
    if (!_livePreviewEnabled) return;
    if (_availableTargetRanks.isEmpty) {
      if (mounted) {
        setState(() {
          _scene = null;
          _isComputingPreview = false;
        });
      }
      return;
    }
    if (immediate) {
      unawaited(_runPreview());
      return;
    }
    _debounceTimer = Timer(const Duration(milliseconds: 90), () {
      if (mounted) {
        unawaited(_runPreview());
      }
    });
  }

  Future<void> _runPreview() async {
    if (_availableTargetRanks.isEmpty) {
      if (mounted) {
        setState(() {
          _scene = null;
          _isComputingPreview = false;
        });
      }
      return;
    }
    final seq = ++_previewSeq;
    setState(() {
      _isComputingPreview = true;
      _errorMessage = null;
    });
    try {
      final worker = await _getOrCreateWorker();
      if (_disposed || !mounted) return;
      final scene = await worker.computePreview(_config);
      if (!mounted || seq != _previewSeq) return;
      if (scene == null) {
        setState(() {
          _isComputingPreview = false;
        });
        return;
      }
      setState(() {
        _scene = scene;
        _isComputingPreview = false;
      });
    } catch (e) {
      if (!mounted || seq != _previewSeq) return;
      setState(() {
        _isComputingPreview = false;
        _errorMessage = 'Preview error: ${_cleanError(e)}';
      });
    }
  }

  void _resetZoom() {
    _previewTransformController.value = Matrix4.identity();
  }

  void _adjustZoom(double factor) {
    final current = _previewTransformController.value.getMaxScaleOnAxis();
    if (current <= 0) return;
    final target = (current * factor).clamp(0.5, 64.0);
    final appliedFactor = target / current;
    if ((appliedFactor - 1.0).abs() < 1e-6) return;
    if (_lastViewportSize.width > 0 && _lastViewportSize.height > 0) {
      final cx = _lastViewportSize.width * 0.5;
      final cy = _lastViewportSize.height * 0.5;
      final focalMatrix = Matrix4.identity()
        ..translateByDouble(cx, cy, 0.0, 1.0)
        ..scaleByDouble(appliedFactor, appliedFactor, 1.0, 1.0)
        ..translateByDouble(-cx, -cy, 0.0, 1.0);
      _previewTransformController.value =
          focalMatrix.multiplied(_previewTransformController.value);
    } else {
      final m = Matrix4.copy(_previewTransformController.value)
        ..scaleByDouble(appliedFactor, appliedFactor, 1.0, 1.0);
      _previewTransformController.value = m;
    }
  }

  String _buildSuggestedFilename(CladogramExportFormat format) {
    final rawName = widget.rootTaxon.scientificName.trim();
    final safeName = rawName
        .replaceAll(RegExp(r'[<>:"/\\|?*\x00-\x1F]'), '')
        .replaceAll(RegExp(r'\s+'), '_');
    final safeRank = _config.targetRank.trim().replaceAll(RegExp(r'\s+'), '_');
    final layoutTag = _config.layoutType == CladogramLayoutType.circular
        ? 'circular'
        : 'conventional';
    final ext = format == CladogramExportFormat.svg ? 'svg' : 'pdf';
    final prefix = safeName.isNotEmpty ? safeName : 'taxon_${widget.rootTaxon.taxId}';
    return '${prefix}_to_${safeRank}_$layoutTag.$ext';
  }

  String _buildStagingPath(String ext) {
    final ts = DateTime.now().microsecondsSinceEpoch;
    return '${Directory.systemTemp.path}${Platform.pathSeparator}'
        'phylosurf_stage_$ts.$ext';
  }

  void _tryDeleteFile(String path) {
    try {
      final file = File(path);
      if (file.existsSync()) {
        file.deleteSync();
      }
    } catch (_) {}
  }

  Future<void> _handleSave(CladogramExportFormat format) async {
    if (_isBusy) return;

    final isSvg = format == CladogramExportFormat.svg;
    final customPicker = isSvg ? widget.pickSaveSvgPath : widget.pickSavePath;
    final picker = customPicker ??
        ({required String suggestedName, required String title}) =>
            CladogramExportPlatform.pickSaveTarget(
              format: format,
              suggestedName: suggestedName,
              title: title,
            );

    setState(() => _isPickingPath = true);
    String? chosenPath;
    try {
      chosenPath = await picker(
        suggestedName: _buildSuggestedFilename(format),
        title: isSvg ? 'Export Cladogram as SVG' : 'Export Cladogram as PDF',
      );
    } finally {
      if (mounted) {
        setState(() => _isPickingPath = false);
      }
    }
    if (!mounted || chosenPath == null || chosenPath.trim().isEmpty) {
      return;
    }

    final trimmedPath = chosenPath.trim();
    final isContentUri = trimmedPath.startsWith('content://');
    final ext = isSvg ? 'svg' : 'pdf';
    final normalizedPath = isContentUri
        ? trimmedPath
        : (trimmedPath.toLowerCase().endsWith('.$ext')
            ? trimmedPath
            : '$trimmedPath.$ext');

    setState(() {
      _isExporting = true;
      _errorMessage = null;
    });
    _setKeepAwake(true);

    String? stagingPath;
    try {
      final worker = await _getOrCreateWorker();
      if (_disposed || !mounted) return;

      final exportOutputPath = isContentUri
          ? (stagingPath = _buildStagingPath(ext))
          : normalizedPath;

      final workerResult = await worker.exportToPdf(
        config: _config,
        outputPath: exportOutputPath,
        format: format,
      );
      if (!mounted) return;

      late final CladogramPdfExportResult finalResult;
      if (isContentUri) {
        final copier = widget.copyToContentUri ??
            CladogramExportPlatform.copyFileToContentUri;
        final copied = await copier(
          sourcePath: exportOutputPath,
          targetUri: trimmedPath,
        );
        if (!copied) {
          throw StateError('Could not write file to selected destination.');
        }
        finalResult = CladogramPdfExportResult(
          outputPath: trimmedPath,
          byteCount: workerResult.byteCount,
          stats: workerResult.stats,
          format: workerResult.format,
        );
      } else {
        finalResult = workerResult;
      }

      if (!mounted) return;

      if (_openAfterExport) {
        final opener = widget.openFile ??
            (String path) => CladogramExportPlatform.openExportedFile(
                  path,
                  format: format,
                );
        unawaited(opener(finalResult.outputPath));
      }

      Navigator.of(context).pop(finalResult);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _isExporting = false;
        _errorMessage =
            'Failed to save ${isSvg ? 'SVG' : 'PDF'}: ${_cleanError(e)}';
      });
    } finally {
      _setKeepAwake(false);
      if (stagingPath != null) {
        _tryDeleteFile(stagingPath);
      }
    }
  }

  Future<void> _handleShare(CladogramExportFormat format) async {
    if (_isBusy) return;

    final isSvg = format == CladogramExportFormat.svg;
    final ext = isSvg ? 'svg' : 'pdf';
    final suggestedName = _buildSuggestedFilename(format);
    final stagingPath = _buildStagingPath(ext);

    setState(() {
      _isExporting = true;
      _errorMessage = null;
    });
    _setKeepAwake(true);

    var deleteStagingOnExit = true;
    try {
      final worker = await _getOrCreateWorker();
      if (_disposed || !mounted) return;

      await worker.exportToPdf(
        config: _config,
        outputPath: stagingPath,
        format: format,
      );
      if (!mounted) return;

      final sharer =
          widget.shareFile ?? CladogramExportPlatform.shareExportedFile;
      final shared = await sharer(
        sourcePath: stagingPath,
        fileName: suggestedName,
        format: format,
        subject: '${widget.rootTaxon.scientificName} cladogram',
      );
      if (!mounted) return;

      if (!shared) {
        setState(() {
          _isExporting = false;
          _errorMessage = 'Could not share ${isSvg ? 'SVG' : 'PDF'} file.';
        });
      } else {
        deleteStagingOnExit = false;
        setState(() {
          _isExporting = false;
        });
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _isExporting = false;
        _errorMessage =
            'Failed to share ${isSvg ? 'SVG' : 'PDF'}: ${_cleanError(e)}';
      });
    } finally {
      _setKeepAwake(false);
      if (deleteStagingOnExit) {
        _tryDeleteFile(stagingPath);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final size = MediaQuery.sizeOf(context);
    final availableRanks = _availableTargetRanks;
    final isCompactDialog = size.width < 760 || size.height < 480;

    if (isCompactDialog) {
      final isShortLandscape = size.height < 560;
      return PopScope(
        canPop: !_isBusy,
        child: Dialog.fullscreen(
          child: SafeArea(
            child: Column(
              children: [
                _buildCompactHeader(
                  theme,
                  isShortLandscape: isShortLandscape,
                ),
                const Divider(height: 1),
                if (isShortLandscape)
                  Expanded(
                    child: _mobileSectionIndex == 0
                        ? _buildPreviewPane(
                            theme,
                            availableRanks,
                            isCompact: true,
                            isShortLandscape: true,
                          )
                        : _buildControlsPane(
                            theme,
                            availableRanks,
                            isCompact: true,
                          ),
                  )
                else ...[
                  Expanded(
                    flex: _mobilePreviewExpanded ? 1 : 4,
                    child: _buildPreviewPane(
                      theme,
                      availableRanks,
                      isCompact: true,
                      isShortLandscape: false,
                    ),
                  ),
                  if (!_mobilePreviewExpanded) ...[
                    const Divider(height: 1),
                    Expanded(
                      flex: 5,
                      child: _buildControlsPane(
                        theme,
                        availableRanks,
                        isCompact: true,
                      ),
                    ),
                  ],
                ],
                const Divider(height: 1),
                _buildCompactFooter(theme, availableRanks.isNotEmpty),
              ],
            ),
          ),
        ),
      );
    }

    final dialogWidth = math.min(size.width * 0.92, 1180.0);
    final dialogHeight = math.min(size.height * 0.90, 780.0);

    return PopScope(
      canPop: !_isBusy,
      child: Dialog(
        insetPadding: const EdgeInsets.all(20),
        clipBehavior: Clip.antiAlias,
        child: SizedBox(
          width: dialogWidth,
          height: dialogHeight,
          child: Column(
            children: [
              _buildHeader(theme),
              const Divider(height: 1),
              Expanded(
                child: Row(
                  children: [
                    SizedBox(
                      width: 348,
                      child: _buildControlsPane(
                        theme,
                        availableRanks,
                        isCompact: false,
                      ),
                    ),
                    const VerticalDivider(width: 1),
                    Expanded(
                      child: _buildPreviewPane(
                        theme,
                        availableRanks,
                        isCompact: false,
                        isShortLandscape: false,
                      ),
                    ),
                  ],
                ),
              ),
              const Divider(height: 1),
              _buildFooter(theme, availableRanks.isNotEmpty),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildCompactHeader(
    ThemeData theme, {
    required bool isShortLandscape,
  }) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 6, 12, 6),
      child: Row(
        children: [
          IconButton(
            tooltip: 'Close',
            onPressed:
                _isBusy ? null : () => Navigator.of(context).pop(null),
            icon: const Icon(Icons.close),
          ),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  'Export Vector Cladogram',
                  style: theme.textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                Text(
                  'Root: ${widget.rootTaxon.scientificName} '
                  '(${formatRankDisplayName(widget.rootTaxon.rank)})',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ],
            ),
          ),
          if (isShortLandscape) ...[
            const SizedBox(width: 8),
            SegmentedButton<int>(
              key: const ValueKey('export_mobile_section_segmented'),
              showSelectedIcon: false,
              style: const ButtonStyle(
                visualDensity: VisualDensity.compact,
                padding: WidgetStatePropertyAll(
                  EdgeInsets.symmetric(horizontal: 10),
                ),
              ),
              segments: const [
                ButtonSegment(value: 0, label: Text('Preview')),
                ButtonSegment(value: 1, label: Text('Options')),
              ],
              selected: {_mobileSectionIndex},
              onSelectionChanged: (sel) =>
                  setState(() => _mobileSectionIndex = sel.first),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildHeader(ThemeData theme) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 14, 12, 14),
      child: Row(
        children: [
          Icon(
            Icons.picture_as_pdf_outlined,
            color: theme.colorScheme.primary,
            size: 22,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Export Vector Cladogram (PDF / SVG)',
                  style: theme.textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  'Root: ${widget.rootTaxon.scientificName} '
                  '(${formatRankDisplayName(widget.rootTaxon.rank)} · '
                  'TaxID ${widget.rootTaxon.taxId})',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ],
            ),
          ),
          IconButton(
            tooltip: 'Close',
            onPressed:
                _isBusy ? null : () => Navigator.of(context).pop(null),
            icon: const Icon(Icons.close),
          ),
        ],
      ),
    );
  }

  Widget _buildControlsPane(
    ThemeData theme,
    List<String> availableRanks, {
    required bool isCompact,
  }) {
    final isFixedPage = _config.pagePreset != CladogramPagePreset.autoFit;
    final isCircular = _config.layoutType == CladogramLayoutType.circular;
    final isAndroid = CladogramExportPlatform.isAndroid;
    final compactSegmentStyle = isCompact
        ? const ButtonStyle(
            visualDensity: VisualDensity.compact,
            padding: WidgetStatePropertyAll(
              EdgeInsets.symmetric(horizontal: 6),
            ),
          )
        : null;

    return SingleChildScrollView(
      padding: EdgeInsets.fromLTRB(
        16,
        isCompact ? 10 : 14,
        16,
        isCompact ? 16 : 20,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _sectionTitle(theme, 'Taxonomic Scope'),
          const SizedBox(height: 8),
          if (availableRanks.isEmpty)
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: theme.colorScheme.surfaceContainerHighest,
                borderRadius: BorderRadius.circular(8),
              ),
              child: Text(
                _noAvailableRanksMessage,
                style: theme.textTheme.bodySmall,
              ),
            )
          else
            DropdownButtonFormField<String>(
              key: const ValueKey('export_target_rank_dropdown'),
              initialValue: availableRanks.contains(_config.targetRank)
                  ? _config.targetRank
                  : availableRanks.first,
              isExpanded: true,
              decoration: const InputDecoration(
                labelText: 'Export down to rank',
                border: OutlineInputBorder(),
                isDense: true,
              ),
              items: availableRanks.map((rank) {
                final isMajor = kMajorTaxonomicRanks.contains(rank);
                return DropdownMenuItem<String>(
                  value: rank,
                  child: Text(
                    formatRankDisplayName(rank),
                    style: TextStyle(
                      fontWeight: isMajor ? FontWeight.w600 : FontWeight.w400,
                    ),
                  ),
                );
              }).toList(),
              onChanged: _isBusy
                  ? null
                  : (value) {
                      if (value != null) {
                        _updateConfig(
                          _config.copyWith(targetRank: value),
                          immediate: true,
                        );
                      }
                    },
            ),
          const SizedBox(height: 8),
          _compactSwitch(
            key: const ValueKey('export_hide_nonspecific_switch'),
            label: 'Hide non-specific taxa (sp., Candidatus)',
            value: _config.hideNonSpecific,
            onChanged: (v) => _updateConfig(_config.copyWith(hideNonSpecific: v)),
          ),
          _compactSwitch(
            key: const ValueKey('export_hide_subspecies_switch'),
            label: 'Hide subspecies & strains',
            value: _config.hideSubspecies,
            onChanged: (v) => _updateConfig(_config.copyWith(hideSubspecies: v)),
          ),
          _compactSwitch(
            key: const ValueKey('export_collapse_unranked_switch'),
            label: 'Collapse single-child unranked nodes',
            value: _config.collapseMonotypicUnranked,
            onChanged: (v) => _updateConfig(
              _config.copyWith(collapseMonotypicUnranked: v),
            ),
          ),
          _compactSwitch(
            key: const ValueKey('export_ladderize_switch'),
            label: 'Sort branches by clade size (ladderize)',
            value: _config.ladderize,
            onChanged: (v) => _updateConfig(_config.copyWith(ladderize: v)),
          ),
          const SizedBox(height: 14),
          _sectionTitle(theme, 'Tree Layout'),
          const SizedBox(height: 8),
          SizedBox(
            width: double.infinity,
            child: SegmentedButton<CladogramLayoutType>(
              key: const ValueKey('export_layout_type_segmented'),
              showSelectedIcon: !isCompact,
              style: compactSegmentStyle,
              segments: const [
                ButtonSegment(
                  value: CladogramLayoutType.conventional,
                  icon: Icon(Icons.account_tree_outlined, size: 16),
                  label: Text(
                    'Conventional',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                ButtonSegment(
                  value: CladogramLayoutType.circular,
                  icon: Icon(Icons.track_changes_outlined, size: 16),
                  label: Text(
                    'Circular',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ],
              selected: {_config.layoutType},
              onSelectionChanged: _isBusy
                  ? null
                  : (selection) => _updateConfig(
                        _config.copyWith(layoutType: selection.first),
                        immediate: true,
                      ),
            ),
          ),
          const SizedBox(height: 8),
          SizedBox(
            width: double.infinity,
            child: SegmentedButton<CladogramBranchStyle>(
              key: const ValueKey('export_branch_style_segmented'),
              showSelectedIcon: !isCompact,
              style: compactSegmentStyle,
              segments: const [
                ButtonSegment(
                  value: CladogramBranchStyle.orthogonal,
                  label: Text(
                    'Orthogonal',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                ButtonSegment(
                  value: CladogramBranchStyle.curved,
                  label: Text(
                    'Curved',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                ButtonSegment(
                  value: CladogramBranchStyle.slanted,
                  label: Text(
                    'Slanted',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ],
              selected: {_config.branchStyle},
              onSelectionChanged: _isBusy
                  ? null
                  : (selection) => _updateConfig(
                        _config.copyWith(branchStyle: selection.first),
                      ),
            ),
          ),
          const SizedBox(height: 6),
          _compactSwitch(
            key: const ValueKey('export_align_tips_switch'),
            label: isCircular
                ? 'Align all tips on outer ring'
                : 'Align all tips along right edge',
            value: _config.alignTips,
            onChanged: (v) => _updateConfig(_config.copyWith(alignTips: v)),
          ),
          if (isCircular) ...[
            _compactSwitch(
              key: const ValueKey('export_highlight_clades_switch'),
              label: 'Highlight polytypic clades (wedges & arcs)',
              value: _config.highlightPolytypicClades,
              onChanged: (v) =>
                  _updateConfig(_config.copyWith(highlightPolytypicClades: v)),
            ),
            const SizedBox(height: 4),
            Row(
              children: [
                Expanded(
                  child: Text(
                    'Open wedge gap',
                    style: theme.textTheme.bodySmall,
                  ),
                ),
                Text(
                  '${_config.circularOpenAngleDeg.round()}°',
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
            Slider(
              value: _config.circularOpenAngleDeg,
              min: 0,
              max: 60,
              divisions: 12,
              onChanged: _isBusy
                  ? null
                  : (v) =>
                      _updateConfig(_config.copyWith(circularOpenAngleDeg: v)),
            ),
          ],
          const SizedBox(height: 14),
          _sectionTitle(theme, 'Page Size & Vector Scale'),
          const SizedBox(height: 8),
          DropdownButtonFormField<CladogramPagePreset>(
            key: const ValueKey('export_page_preset_dropdown'),
            initialValue: _config.pagePreset,
            isExpanded: true,
            decoration: const InputDecoration(
              labelText: 'Canvas / Paper size',
              border: OutlineInputBorder(),
              isDense: true,
            ),
            items: CladogramPagePreset.values
                .map(
                  (preset) => DropdownMenuItem<CladogramPagePreset>(
                    value: preset,
                    child: Text(pagePresetLabel(preset)),
                  ),
                )
                .toList(),
            onChanged: _isBusy
                ? null
                : (value) {
                    if (value != null) {
                      _updateConfig(
                        _config.copyWith(pagePreset: value),
                        immediate: true,
                      );
                    }
                  },
          ),
          if (isFixedPage) ...[
            const SizedBox(height: 8),
            SizedBox(
              width: double.infinity,
              child: SegmentedButton<CladogramPageOrientation>(
                key: const ValueKey('export_orientation_segmented'),
                showSelectedIcon: !isCompact,
                style: compactSegmentStyle,
                segments: const [
                  ButtonSegment(
                    value: CladogramPageOrientation.portrait,
                    icon: Icon(Icons.crop_portrait, size: 16),
                    label: Text(
                      'Portrait',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  ButtonSegment(
                    value: CladogramPageOrientation.landscape,
                    icon: Icon(Icons.crop_landscape, size: 16),
                    label: Text(
                      'Landscape',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ],
                selected: {_config.orientation},
                onSelectionChanged: _isBusy
                    ? null
                    : (selection) => _updateConfig(
                          _config.copyWith(orientation: selection.first),
                        ),
              ),
            ),
          ],
          const SizedBox(height: 8),
          SizedBox(
            width: double.infinity,
            child: SegmentedButton<CladogramDensity>(
              key: const ValueKey('export_density_segmented'),
              showSelectedIcon: !isCompact,
              style: compactSegmentStyle,
              segments: const [
                ButtonSegment(
                  value: CladogramDensity.compact,
                  label: Text(
                    'Compact',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                ButtonSegment(
                  value: CladogramDensity.balanced,
                  label: Text(
                    'Balanced',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                ButtonSegment(
                  value: CladogramDensity.spacious,
                  label: Text(
                    'Spacious',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ],
              selected: {_config.density},
              onSelectionChanged: _isBusy
                  ? null
                  : (selection) =>
                      _updateConfig(_config.copyWith(density: selection.first)),
            ),
          ),
          const SizedBox(height: 6),
          Row(
            children: [
              Expanded(
                child: Text(
                  'Font size scale',
                  style: theme.textTheme.bodySmall,
                ),
              ),
              Text(
                '${(_config.fontSizeScale * 100).round()}%',
                key: const ValueKey('export_font_scale_value_text'),
                style: theme.textTheme.labelSmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
          Slider(
            key: const ValueKey('export_font_scale_slider'),
            value: _config.fontSizeScale,
            min: 0.70,
            max: 1.80,
            divisions: 22,
            onChanged: _isBusy
                ? null
                : (v) => _updateConfig(_config.copyWith(fontSizeScale: v)),
          ),
          const SizedBox(height: 4),
          Row(
            children: [
              Expanded(
                child: Text(
                  'Branch line thickness',
                  style: theme.textTheme.bodySmall,
                ),
              ),
              Text(
                '${_config.lineWidthPt.toStringAsFixed(1)} pt',
                style: theme.textTheme.labelSmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
          Slider(
            value: _config.lineWidthPt,
            min: 0.4,
            max: 2.0,
            divisions: 16,
            onChanged: _isBusy
                ? null
                : (v) => _updateConfig(_config.copyWith(lineWidthPt: v)),
          ),
          const SizedBox(height: 12),
          _sectionTitle(theme, 'Labels & Styling'),
          const SizedBox(height: 8),
          DropdownButtonFormField<CladogramColorScheme>(
            key: const ValueKey('export_color_scheme_dropdown'),
            initialValue: _config.colorScheme,
            isExpanded: true,
            decoration: const InputDecoration(
              labelText: 'Color theme',
              border: OutlineInputBorder(),
              isDense: true,
            ),
            items: const [
              DropdownMenuItem(
                value: CladogramColorScheme.phyloSurfTeal,
                child: Text('PhyloSurf Teal'),
              ),
              DropdownMenuItem(
                value: CladogramColorScheme.cladeColors,
                child: Text('Color by major sub-clades'),
              ),
              DropdownMenuItem(
                value: CladogramColorScheme.monochrome,
                child: Text('Print Monochrome (B&W)'),
              ),
            ],
            onChanged: _isBusy
                ? null
                : (value) {
                    if (value != null) {
                      _updateConfig(_config.copyWith(colorScheme: value));
                    }
                  },
          ),
          const SizedBox(height: 8),
          Text(
            'Internal node labels',
            style: theme.textTheme.labelMedium?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 4),
          SizedBox(
            width: double.infinity,
            child: SegmentedButton<InternalLabelMode>(
              key: const ValueKey('export_internal_labels_segmented'),
              showSelectedIcon: !isCompact,
              style: compactSegmentStyle,
              segments: const [
                ButtonSegment(
                  value: InternalLabelMode.none,
                  label: Text('None'),
                ),
                ButtonSegment(
                  value: InternalLabelMode.majorRanks,
                  label: Text('Major'),
                ),
                ButtonSegment(
                  value: InternalLabelMode.all,
                  label: Text('All'),
                ),
              ],
              selected: {_config.internalLabelMode},
              onSelectionChanged: _isBusy
                  ? null
                  : (selection) => _updateConfig(
                        _config.copyWith(internalLabelMode: selection.first),
                      ),
            ),
          ),
          const SizedBox(height: 6),
          _compactSwitch(
            key: const ValueKey('export_italicize_switch'),
            label: 'Italicize Latin genus & species epithets',
            value: _config.italicizeScientificNames,
            onChanged: (v) =>
                _updateConfig(_config.copyWith(italicizeScientificNames: v)),
          ),
          _compactSwitch(
            key: const ValueKey('export_soften_genus_switch'),
            label: 'Soften genus names (slate + dark epithet)',
            value: _config.softenRepeatedGenus,
            onChanged: (v) =>
                _updateConfig(_config.copyWith(softenRepeatedGenus: v)),
          ),
          _compactSwitch(
            key: const ValueKey('export_abbreviate_genus_switch'),
            label: 'Abbreviate polytypic genera (e.g. E. coli)',
            value: _config.abbreviateRepeatedGenus,
            onChanged: (v) =>
                _updateConfig(_config.copyWith(abbreviateRepeatedGenus: v)),
          ),
          _compactSwitch(
            key: const ValueKey('export_common_names_switch'),
            label: 'Show common names',
            value: _config.showCommonNames,
            onChanged: (v) =>
                _updateConfig(_config.copyWith(showCommonNames: v)),
          ),
          _compactSwitch(
            key: const ValueKey('export_rank_tags_switch'),
            label: 'Show rank tags',
            value: _config.showRankTags,
            onChanged: (v) => _updateConfig(_config.copyWith(showRankTags: v)),
          ),
          _compactSwitch(
            key: const ValueKey('export_taxids_switch'),
            label: 'Show NCBI TaxIDs',
            value: _config.showTaxIds,
            onChanged: (v) => _updateConfig(_config.copyWith(showTaxIds: v)),
          ),
          _compactSwitch(
            key: const ValueKey('export_header_footer_switch'),
            label: 'Show title header & footer',
            value: _config.showHeaderAndFooter,
            onChanged: (v) =>
                _updateConfig(_config.copyWith(showHeaderAndFooter: v)),
          ),
          const SizedBox(height: 8),
          DropdownButtonFormField<int>(
            key: const ValueKey('export_max_tips_dropdown'),
            initialValue: _config.maxTips,
            isExpanded: true,
            decoration: const InputDecoration(
              labelText: 'Safety cap (max tips)',
              border: OutlineInputBorder(),
              isDense: true,
            ),
            items: [
              DropdownMenuItem(
                value: 1000,
                child: Text(isAndroid ? '1,000 tips (default)' : '1,000 tips'),
              ),
              DropdownMenuItem(
                value: 3000,
                child: Text(isAndroid ? '3,000 tips' : '3,000 tips (default)'),
              ),
              const DropdownMenuItem(value: 5000, child: Text('5,000 tips')),
              const DropdownMenuItem(value: 10000, child: Text('10,000 tips')),
              const DropdownMenuItem(
                value: 15000,
                child: Text('15,000 tips (max)'),
              ),
            ],
            onChanged: _isBusy
                ? null
                : (value) {
                    if (value != null) {
                      _updateConfig(_config.copyWith(maxTips: value));
                    }
                  },
          ),
          if (isCompact) ...[
            const SizedBox(height: 8),
            _compactSwitch(
              key: const ValueKey('export_open_after_switch'),
              label: 'Open file after saving',
              value: _openAfterExport,
              onChanged: (v) => setState(() => _openAfterExport = v),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildPreviewPane(
    ThemeData theme,
    List<String> availableRanks, {
    required bool isCompact,
    required bool isShortLandscape,
  }) {
    final stats = _scene?.stats;
    final deskColor = theme.brightness == Brightness.dark
        ? const Color(0xFF1E293B)
        : const Color(0xFFE2E8F0);

    final statsWrap = Wrap(
      spacing: 8,
      runSpacing: 4,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        if (stats != null)
          Text(
            '${stats.tipCount} tips · ${stats.totalNodes} nodes · '
            '${stats.widthMm.round()} × ${stats.heightMm.round()} mm · '
            '${stats.effectiveFontSizePt.toStringAsFixed(1)} pt',
            key: const ValueKey('export_preview_stats_text'),
            style: theme.textTheme.labelMedium?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          )
        else
          Text(
            'Vector preview',
            style: theme.textTheme.labelMedium?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        if (stats != null && stats.truncatedByCap)
          _warningPill(
            theme,
            'Capped at ${_config.maxTips} tips',
          ),
        if (stats != null && stats.isCrowded)
          _warningPill(
            theme,
            'Tight labels — try Auto-fit or larger page',
          ),
        if (stats != null && stats.skippedRankLeafCount > 0)
          _warningPill(
            theme,
            '${stats.skippedRankLeafCount} ended above target',
          ),
        if (stats != null && stats.tipCount <= 1)
          _warningPill(
            theme,
            'No child taxa found at target rank',
          ),
      ],
    );

    final livePreviewToggle = Tooltip(
      message: 'Toggle live preview rendering',
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            'Preview',
            style: theme.textTheme.labelSmall,
          ),
          if (isCompact)
            const SizedBox(width: 4),
          if (isCompact)
            SizedBox(
              width: 44,
              height: 28,
              child: FittedBox(
                fit: BoxFit.contain,
                child: Switch(
                  key: const ValueKey('export_live_preview_switch'),
                  value: _livePreviewEnabled,
                  onChanged: _isBusy
                      ? null
                      : (enabled) {
                          setState(() {
                            _livePreviewEnabled = enabled;
                          });
                          if (enabled) {
                            _schedulePreview(immediate: true);
                          }
                        },
                ),
              ),
            )
          else
            Transform.scale(
              scale: 0.78,
              child: Switch(
                key: const ValueKey('export_live_preview_switch'),
                value: _livePreviewEnabled,
                onChanged: _isBusy
                    ? null
                    : (enabled) {
                        setState(() {
                          _livePreviewEnabled = enabled;
                        });
                        if (enabled) {
                          _schedulePreview(immediate: true);
                        }
                      },
              ),
            ),
        ],
      ),
    );

    final zoomControls = <Widget>[
      IconButton(
        tooltip: 'Zoom out',
        visualDensity: VisualDensity.compact,
        onPressed: _scene == null ? null : () => _adjustZoom(0.75),
        icon: const Icon(Icons.zoom_out, size: 18),
      ),
      ValueListenableBuilder<Matrix4>(
        valueListenable: _previewTransformController,
        builder: (context, matrix, _) {
          final pct = (matrix.getMaxScaleOnAxis() * 100).round();
          return TextButton(
            style: TextButton.styleFrom(
              visualDensity: VisualDensity.compact,
              padding: const EdgeInsets.symmetric(horizontal: 6),
              minimumSize: Size(isCompact ? 36 : 44, 28),
            ),
            onPressed: _scene == null ? null : _resetZoom,
            child: Text('$pct%'),
          );
        },
      ),
      IconButton(
        tooltip: 'Zoom in',
        visualDensity: VisualDensity.compact,
        onPressed: _scene == null ? null : () => _adjustZoom(1.35),
        icon: const Icon(Icons.zoom_in, size: 18),
      ),
    ];

    return Column(
      children: [
        Container(
          padding: isCompact
              ? const EdgeInsets.fromLTRB(10, 4, 4, 2)
              : const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
          color: theme.colorScheme.surfaceContainerLow,
          child: isCompact
              ? Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Padding(
                      padding: const EdgeInsets.only(right: 6, top: 2),
                      child: statsWrap,
                    ),
                    Row(
                      children: [
                        livePreviewToggle,
                        const Spacer(),
                        ...zoomControls,
                        if (!isShortLandscape)
                          IconButton(
                            key: const ValueKey(
                              'export_mobile_expand_preview_button',
                            ),
                            tooltip: _mobilePreviewExpanded
                                ? 'Show options'
                                : 'Expand preview',
                            visualDensity: VisualDensity.compact,
                            onPressed: () => setState(
                              () => _mobilePreviewExpanded =
                                  !_mobilePreviewExpanded,
                            ),
                            icon: Icon(
                              _mobilePreviewExpanded
                                  ? Icons.fullscreen_exit
                                  : Icons.fullscreen,
                              size: 18,
                            ),
                          ),
                      ],
                    ),
                  ],
                )
              : Row(
                  children: [
                    Expanded(child: statsWrap),
                    livePreviewToggle,
                    ...zoomControls,
                  ],
                ),
        ),
        const Divider(height: 1),
        Expanded(
          child: Container(
            color: deskColor,
            child: Stack(
              children: [
                if (!_livePreviewEnabled)
                  Center(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.visibility_off_outlined,
                          size: 36,
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                        const SizedBox(height: 8),
                        Text(
                          'Live preview paused',
                          style: theme.textTheme.titleSmall,
                        ),
                        const SizedBox(height: 4),
                        Text(
                          'PDF and SVG export will still render the full vector cladogram.',
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                  )
                else if (availableRanks.isEmpty)
                  Center(
                    child: Padding(
                      padding: const EdgeInsets.all(24),
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 420),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              Icons.account_tree_outlined,
                              size: 36,
                              color: theme.colorScheme.onSurfaceVariant,
                            ),
                            const SizedBox(height: 8),
                            Text(
                              _noAvailableRanksMessage,
                              style: theme.textTheme.bodyMedium?.copyWith(
                                color: theme.colorScheme.onSurfaceVariant,
                              ),
                              textAlign: TextAlign.center,
                            ),
                          ],
                        ),
                      ),
                    ),
                  )
                else if (_errorMessage != null && _scene == null)
                  Center(
                    child: Padding(
                      padding: const EdgeInsets.all(24),
                      child: Text(
                        _errorMessage!,
                        style: theme.textTheme.bodyMedium?.copyWith(
                          color: theme.colorScheme.error,
                        ),
                        textAlign: TextAlign.center,
                      ),
                    ),
                  )
                else if (_scene != null)
                  LayoutBuilder(
                    builder: (context, constraints) {
                      _lastViewportSize = constraints.biggest;
                      final scene = _scene!;
                      final pad = isCompact ? 10.0 : 20.0;
                      final availW =
                          math.max(40.0, constraints.maxWidth - pad * 2);
                      final availH =
                          math.max(40.0, constraints.maxHeight - pad * 2);
                      final aspect = scene.widthPt / scene.heightPt;

                      double sheetW;
                      double sheetH;
                      if (availW / availH > aspect) {
                        sheetH = availH;
                        sheetW = sheetH * aspect;
                      } else {
                        sheetW = availW;
                        sheetH = sheetW / aspect;
                      }

                      final sheetOffset = Offset(
                        (constraints.maxWidth - sheetW) * 0.5,
                        (constraints.maxHeight - sheetH) * 0.5,
                      );

                      return InteractiveViewer(
                        key: const ValueKey('export_preview_interactive_viewer'),
                        transformationController: _previewTransformController,
                        minScale: 0.5,
                        maxScale: 64.0,
                        boundaryMargin: const EdgeInsets.all(160),
                        child: SizedBox(
                          width: constraints.maxWidth,
                          height: constraints.maxHeight,
                          child: Center(
                            child: Container(
                              width: sheetW,
                              height: sheetH,
                              decoration: BoxDecoration(
                                color: Colors.white,
                                boxShadow: [
                                  BoxShadow(
                                    color: Colors.black.withValues(alpha: 0.18),
                                    blurRadius: 16,
                                    offset: const Offset(0, 4),
                                  ),
                                ],
                              ),
                              child: ClipRect(
                                child: RepaintBoundary(
                                  child: CustomPaint(
                                    key: const ValueKey('export_preview_canvas'),
                                    size: Size(sheetW, sheetH),
                                    painter: CladogramPreviewPainter(
                                      scene: scene,
                                      transformListenable:
                                          _previewTransformController,
                                      viewportSize: constraints.biggest,
                                      sheetOffset: sheetOffset,
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      );
                    },
                  )
                else
                  const Center(child: CircularProgressIndicator()),
                if (_isComputingPreview)
                  Positioned(
                    top: 12,
                    right: 12,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 6,
                      ),
                      decoration: BoxDecoration(
                        color: theme.colorScheme.surface.withValues(alpha: 0.92),
                        borderRadius: BorderRadius.circular(16),
                        border: Border.all(
                          color: theme.colorScheme.outlineVariant,
                        ),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const SizedBox(
                            width: 14,
                            height: 14,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          ),
                          const SizedBox(width: 8),
                          Text(
                            'Updating preview…',
                            style: theme.textTheme.labelSmall,
                          ),
                        ],
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildFooter(ThemeData theme, bool canExport) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
      child: Row(
        children: [
          Checkbox(
            value: _openAfterExport,
            onChanged: _isBusy
                ? null
                : (v) => setState(() => _openAfterExport = v ?? true),
          ),
          GestureDetector(
            onTap: _isBusy
                ? null
                : () => setState(() => _openAfterExport = !_openAfterExport),
            child: Text(
              'Open file after saving',
              style: theme.textTheme.bodySmall,
            ),
          ),
          const SizedBox(width: 16),
          Expanded(
            child: _errorMessage != null
                ? Text(
                    _errorMessage!,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.error,
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  )
                : (_isExporting
                    ? Row(
                        children: [
                          const SizedBox(
                            width: 14,
                            height: 14,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              'Rendering vector output in background…',
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: theme.colorScheme.onSurfaceVariant,
                              ),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        ],
                      )
                    : const SizedBox.shrink()),
          ),
          TextButton(
            onPressed:
                _isBusy ? null : () => Navigator.of(context).pop(null),
            child: const Text('Cancel'),
          ),
          const SizedBox(width: 8),
          OutlinedButton.icon(
            key: const ValueKey('export_save_svg_button'),
            onPressed: (_isBusy || !canExport)
                ? null
                : () => _handleSave(CladogramExportFormat.svg),
            icon: const Icon(Icons.code_outlined, size: 17),
            label: const Text('Save SVG…'),
          ),
          const SizedBox(width: 8),
          FilledButton.icon(
            key: const ValueKey('export_save_pdf_button'),
            onPressed: (_isBusy || !canExport)
                ? null
                : () => _handleSave(CladogramExportFormat.pdf),
            icon: const Icon(Icons.download_outlined, size: 18),
            label: Text(_isExporting ? 'Exporting…' : 'Save PDF…'),
          ),
        ],
      ),
    );
  }

  Widget _buildCompactFooter(ThemeData theme, bool canExport) {
    final canShare =
        widget.shareFile != null || CladogramExportPlatform.supportsShareFile;

    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 10),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (_errorMessage != null) ...[
            Text(
              _errorMessage!,
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.error,
              ),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
            const SizedBox(height: 6),
          ] else if (_isExporting) ...[
            Row(
              children: [
                const SizedBox(
                  width: 14,
                  height: 14,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'Rendering vector output in background…',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 6),
          ],
          Row(
            children: [
              if (canShare) ...[
                PopupMenuButton<CladogramExportFormat>(
                  key: const ValueKey('export_mobile_share_button'),
                  tooltip: 'Share cladogram',
                  enabled: !_isBusy && canExport,
                  onSelected: _handleShare,
                  itemBuilder: (context) => const [
                    PopupMenuItem(
                      value: CladogramExportFormat.pdf,
                      child: ListTile(
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        leading: Icon(Icons.picture_as_pdf_outlined),
                        title: Text('Share PDF'),
                      ),
                    ),
                    PopupMenuItem(
                      value: CladogramExportFormat.svg,
                      child: ListTile(
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        leading: Icon(Icons.code_outlined),
                        title: Text('Share SVG'),
                      ),
                    ),
                  ],
                  icon: const Icon(Icons.share_outlined),
                ),
                const SizedBox(width: 4),
              ],
              Expanded(
                child: OutlinedButton.icon(
                  key: const ValueKey('export_save_svg_button'),
                  onPressed: (_isBusy || !canExport)
                      ? null
                      : () => _handleSave(CladogramExportFormat.svg),
                  icon: const Icon(Icons.code_outlined, size: 17),
                  label: const Text(
                    'Save SVG',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: FilledButton.icon(
                  key: const ValueKey('export_save_pdf_button'),
                  onPressed: (_isBusy || !canExport)
                      ? null
                      : () => _handleSave(CladogramExportFormat.pdf),
                  icon: const Icon(Icons.download_outlined, size: 18),
                  label: Text(
                    _isExporting ? 'Exporting…' : 'Save PDF',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _sectionTitle(ThemeData theme, String title) {
    return Text(
      title,
      style: theme.textTheme.labelLarge?.copyWith(
        color: theme.colorScheme.primary,
        fontWeight: FontWeight.w600,
      ),
    );
  }

  Widget _compactSwitch({
    Key? key,
    required String label,
    required bool value,
    required ValueChanged<bool> onChanged,
  }) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 1),
      child: Row(
        children: [
          Expanded(
            child: Text(
              label,
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ),
          Transform.scale(
            scale: 0.78,
            child: Switch(
              key: key,
              value: value,
              onChanged: _isBusy ? null : onChanged,
            ),
          ),
        ],
      ),
    );
  }

  Widget _warningPill(ThemeData theme, String text) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      decoration: BoxDecoration(
        color: theme.colorScheme.tertiaryContainer,
        borderRadius: BorderRadius.circular(10),
      ),
      child: Text(
        text,
        style: theme.textTheme.labelSmall?.copyWith(
          color: theme.colorScheme.onTertiaryContainer,
          fontWeight: FontWeight.w500,
        ),
      ),
    );
  }
}
