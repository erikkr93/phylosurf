import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../scanner/latin_name_extractor.dart';
import '../scanner/ocr_models.dart';
import '../scanner/scan_session_tracker.dart';
import '../services/android_platform_bridge.dart';
import '../services/android_scanner_bridge.dart';
import '../state/taxonomy_controller.dart';
import '../utils/external_links.dart';

/// Full-screen camera scanner that runs on-device OCR, matches detected Latin
/// names against the local NCBI SQLite taxonomy database, and lets the user
/// pick any detected taxon to inspect or locate in the tree.
class CameraScannerPage extends StatefulWidget {
  const CameraScannerPage({
    super.key,
    required this.controller,
    this.ocrSource,
  });

  final TaxonomyController controller;
  final LiveOcrSource? ocrSource;

  @override
  State<CameraScannerPage> createState() => _CameraScannerPageState();
}

class _CameraScannerPageState extends State<CameraScannerPage>
    with WidgetsBindingObserver {
  static const Color _kHighlightTeal = Color(0xFF2DD4BF);
  static const double _kMinZoomRatio = 1.0;
  static const double _kMaxZoomRatio = 6.0;

  late final LiveOcrSource _ocrSource;
  final ScanSessionTracker _tracker = ScanSessionTracker();

  StreamSubscription<OcrFrame>? _frameSub;
  CameraPermissionState? _permissionState;
  bool _checkingPermission = true;
  bool _binomialsOnly = false;
  bool _isFrozen = false;
  bool _isTorchOn = false;
  bool _isLifecyclePaused = false;
  bool _isDisposed = false;

  bool _isResolvingFrame = false;
  OcrFrame? _pendingFrame;
  OcrFrame? _lastFrame;

  List<TrackedScannedTaxon> _trackedTaxa = const [];
  Set<int> _seenVisibleTaxIds = <int>{};

  double _zoomRatio = 1.0;
  double _zoomAtScaleStart = 1.0;
  Offset? _focusReticleOffset;
  Timer? _focusReticleTimer;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _ocrSource = widget.ocrSource ?? const AndroidScannerBridge();
    unawaited(_initPermissionAndStream());
  }

  @override
  void dispose() {
    _isDisposed = true;
    WidgetsBinding.instance.removeObserver(this);
    _focusReticleTimer?.cancel();
    unawaited(_frameSub?.cancel());
    unawaited(_ocrSource.setTorch(false));
    unawaited(_ocrSource.setPaused(true));
    unawaited(AndroidPlatformBridge.setKeepScreenOn(false));
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (_isDisposed) return;
    if (state == AppLifecycleState.inactive ||
        state == AppLifecycleState.paused) {
      _isLifecyclePaused = true;
      unawaited(_ocrSource.setPaused(true));
      unawaited(AndroidPlatformBridge.setKeepScreenOn(false));
      return;
    }

    if (state == AppLifecycleState.resumed) {
      _isLifecyclePaused = false;
      if (_permissionState == CameraPermissionState.permanentlyDenied ||
          _permissionState == CameraPermissionState.denied) {
        unawaited(_recheckPermissionOnResume());
        return;
      }
      if (_permissionState == CameraPermissionState.granted) {
        unawaited(_ocrSource.setPaused(_isFrozen));
        unawaited(AndroidPlatformBridge.setKeepScreenOn(!_isFrozen));
      }
    }
  }

  Future<void> _initPermissionAndStream() async {
    var status = await _ocrSource.checkPermission();
    if (_isDisposed || !mounted) return;

    if (status == CameraPermissionState.denied) {
      status = await _ocrSource.requestPermission();
      if (_isDisposed || !mounted) return;
    }

    _applyPermissionState(status);
  }

  Future<void> _recheckPermissionOnResume() async {
    final status = await _ocrSource.checkPermission();
    if (_isDisposed || !mounted) return;
    _applyPermissionState(status);
  }

  Future<void> _requestPermissionExplicitly() async {
    setState(() => _checkingPermission = true);
    final status = await _ocrSource.requestPermission();
    if (_isDisposed || !mounted) return;
    _applyPermissionState(status);
  }

  void _applyPermissionState(CameraPermissionState status) {
    setState(() {
      _permissionState = status;
      _checkingPermission = false;
    });

    if (status == CameraPermissionState.granted) {
      _ensureFrameSubscription();
      unawaited(_ocrSource.setPaused(_isFrozen || _isLifecyclePaused));
      unawaited(
        AndroidPlatformBridge.setKeepScreenOn(!_isFrozen && !_isLifecyclePaused),
      );
    } else {
      unawaited(AndroidPlatformBridge.setKeepScreenOn(false));
    }
  }

  void _ensureFrameSubscription() {
    if (_frameSub != null) return;
    _frameSub = _ocrSource.frames.listen(_onOcrFrame);
  }

  void _onOcrFrame(OcrFrame frame) {
    if (_isDisposed || _isFrozen || _isLifecyclePaused) return;
    _lastFrame = frame;
    if (_isResolvingFrame) {
      _pendingFrame = frame;
      return;
    }
    unawaited(_processFrameLoop(frame));
  }

  Future<void> _processFrameLoop(OcrFrame initialFrame) async {
    OcrFrame? next = initialFrame;
    _isResolvingFrame = true;
    try {
      while (next != null && !_isDisposed && !_isFrozen && !_isLifecyclePaused) {
        final current = next;
        _pendingFrame = null;
        await _resolveAndTrackFrame(current);
        next = _pendingFrame;
      }
    } finally {
      _isResolvingFrame = false;
    }
  }

  Future<void> _resolveAndTrackFrame(OcrFrame frame) async {
    final candidates = LatinNameExtractor.extract(
      frame,
      binomialsOnly: _binomialsOnly,
      knownGenera: _tracker.knownGenera,
    );

    final List<ScannedTaxonMatch> matches;
    if (candidates.isEmpty) {
      matches = const [];
    } else {
      final queries =
          candidates.map((c) => c.toLookupQuery()).toList(growable: false);
      matches = await widget.controller.resolveScannedCandidates(queries);
    }

    if (_isDisposed || !mounted || _isFrozen || _isLifecyclePaused) return;

    final updated = _tracker.updateWithFrameResults(
      timestampMs: frame.timestampMs,
      candidates: candidates,
      matches: matches,
      binomialsOnly: _binomialsOnly,
    );

    final currentIds = {for (final item in updated) item.match.taxId};
    if (currentIds.difference(_seenVisibleTaxIds).isNotEmpty) {
      HapticFeedback.selectionClick();
    }
    _seenVisibleTaxIds = currentIds;

    setState(() {
      _trackedTaxa = updated;
    });
  }

  Future<void> _toggleFreeze() async {
    final nextFrozen = !_isFrozen;
    _tracker.setFrozen(nextFrozen);
    setState(() {
      _isFrozen = nextFrozen;
    });
    if (!nextFrozen) {
      _pendingFrame = null;
    }
    await _ocrSource.setPaused(nextFrozen);
    await AndroidPlatformBridge.setKeepScreenOn(!nextFrozen);
  }

  Future<void> _toggleTorch() async {
    final desired = !_isTorchOn;
    final actual = await _ocrSource.setTorch(desired);
    if (_isDisposed || !mounted) return;
    setState(() {
      _isTorchOn = actual;
    });
  }

  void _toggleScope() {
    final nextBinomialsOnly = !_binomialsOnly;
    setState(() {
      _binomialsOnly = nextBinomialsOnly;
    });
    final last = _lastFrame;
    if (last != null && !_isFrozen && !_isResolvingFrame) {
      unawaited(_processFrameLoop(last));
    }
  }

  void _clearResults() {
    _tracker.clear();
    _seenVisibleTaxIds = <int>{};
    setState(() {
      _trackedTaxa = const [];
    });
  }

  void _selectTaxon(int taxId, {bool locateInTreeOnly = false}) {
    HapticFeedback.lightImpact();
    Navigator.of(context).pop(
      ScannerSelection(taxId: taxId, locateInTreeOnly: locateInTreeOnly),
    );
  }

  Future<void> _handleBoxTap(List<TrackedScannedTaxon> group) async {
    if (group.length == 1) {
      _selectTaxon(group.first.match.taxId);
      return;
    }

    HapticFeedback.selectionClick();
    final selected = await showModalBottomSheet<ScannerSelection>(
      context: context,
      useSafeArea: true,
      showDragHandle: true,
      builder: (sheetContext) {
        final theme = Theme.of(sheetContext);
        return Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Multiple taxa match "${group.first.match.matchedName}"',
                style: theme.textTheme.titleMedium,
              ),
              const SizedBox(height: 8),
              for (final item in group)
                _DetectedTaxonTile(
                  item: item,
                  onTap: () => Navigator.of(sheetContext).pop(
                    ScannerSelection(taxId: item.match.taxId),
                  ),
                  onLocateInTree: () => Navigator.of(sheetContext).pop(
                    ScannerSelection(
                      taxId: item.match.taxId,
                      locateInTreeOnly: true,
                    ),
                  ),
                ),
            ],
          ),
        );
      },
    );
    if (!mounted || selected == null) return;
    Navigator.of(context).pop(selected);
  }

  void _handlePreviewTapUp(TapUpDetails details, Size viewportSize) {
    if (_isFrozen || viewportSize.isEmpty) return;
    final nx = (details.localPosition.dx / viewportSize.width).clamp(0.0, 1.0);
    final ny = (details.localPosition.dy / viewportSize.height).clamp(0.0, 1.0);
    unawaited(_ocrSource.focusAt(nx, ny));
    _focusReticleTimer?.cancel();
    setState(() {
      _focusReticleOffset = details.localPosition;
    });
    _focusReticleTimer = Timer(const Duration(milliseconds: 850), () {
      if (!mounted) return;
      setState(() => _focusReticleOffset = null);
    });
  }

  void _handleScaleStart(ScaleStartDetails details) {
    _zoomAtScaleStart = _zoomRatio;
  }

  void _handleScaleUpdate(ScaleUpdateDetails details) {
    if ((details.scale - 1.0).abs() < 0.01) return;
    final nextZoom = (_zoomAtScaleStart * details.scale)
        .clamp(_kMinZoomRatio, _kMaxZoomRatio)
        .toDouble();
    if ((nextZoom - _zoomRatio).abs() < 0.03) return;
    _zoomRatio = nextZoom;
    unawaited(_ocrSource.setZoomRatio(nextZoom));
  }

  List<List<TrackedScannedTaxon>> _groupOverlayBoxes(
    List<TrackedScannedTaxon> items,
  ) {
    final inFrame = items
        .where((item) => item.isCurrentlyInFrame && item.box != null)
        .toList(growable: false);
    final groups = <List<TrackedScannedTaxon>>[];
    for (final item in inFrame) {
      final box = item.box!;
      var merged = false;
      for (final group in groups) {
        final rep = group.first.box!;
        final dx = (rep.centerX - box.centerX).abs();
        final dy = (rep.centerY - box.centerY).abs();
        if (dx < 0.03 && dy < 0.025) {
          group.add(item);
          merged = true;
          break;
        }
      }
      if (!merged) {
        groups.add([item]);
      }
    }
    return groups;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final permission = _permissionState;

    return Scaffold(
      backgroundColor: Colors.black,
      body: _checkingPermission
          ? const Center(
              child: CircularProgressIndicator(color: _kHighlightTeal),
            )
          : permission != CameraPermissionState.granted
              ? _buildPermissionView(theme, permission)
              : _buildLiveScannerView(theme),
    );
  }

  Widget _buildPermissionView(
    ThemeData theme,
    CameraPermissionState? permission,
  ) {
    final isPermanentlyDenied =
        permission == CameraPermissionState.permanentlyDenied;
    final isUnavailable = permission == CameraPermissionState.unavailable;

    final String title;
    final String body;
    if (isUnavailable) {
      title = 'Camera unavailable';
      body = 'No usable camera hardware was detected on this device.';
    } else if (isPermanentlyDenied) {
      title = 'Camera permission required';
      body = 'Camera access was permanently denied. Open App Settings and '
          'enable Camera permission so PhyloSurf can scan Latin names locally.';
    } else {
      title = 'Allow camera access';
      body = 'PhyloSurf uses on-device text recognition to identify Latin '
          'scientific names offline. Camera frames never leave your phone.';
    }

    return SafeArea(
      child: Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 420),
            child: Card(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      isUnavailable
                          ? Icons.no_photography_outlined
                          : Icons.document_scanner_outlined,
                      size: 48,
                      color: theme.colorScheme.primary,
                    ),
                    const SizedBox(height: 16),
                    Text(
                      title,
                      style: theme.textTheme.titleLarge,
                      textAlign: TextAlign.center,
                    ),
                    const SizedBox(height: 8),
                    Text(
                      body,
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                      textAlign: TextAlign.center,
                    ),
                    const SizedBox(height: 20),
                    if (!isUnavailable) ...[
                      SizedBox(
                        width: double.infinity,
                        child: FilledButton.icon(
                          key: ValueKey(
                            isPermanentlyDenied
                                ? 'scanner_open_settings_button'
                                : 'scanner_grant_permission_button',
                          ),
                          icon: Icon(
                            isPermanentlyDenied
                                ? Icons.settings_outlined
                                : Icons.camera_alt_outlined,
                          ),
                          label: Text(
                            isPermanentlyDenied
                                ? 'Open App Settings'
                                : 'Grant Camera Permission',
                          ),
                          onPressed: isPermanentlyDenied
                              ? () => unawaited(_ocrSource.openAppSettings())
                              : _requestPermissionExplicitly,
                        ),
                      ),
                      const SizedBox(height: 8),
                    ],
                    SizedBox(
                      width: double.infinity,
                      child: TextButton(
                        onPressed: () => Navigator.of(context).pop(),
                        child: const Text('Back'),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildLiveScannerView(ThemeData theme) {
    final boxGroups = _groupOverlayBoxes(_trackedTaxa);

    return LayoutBuilder(
      builder: (context, constraints) {
        final viewportSize = Size(constraints.maxWidth, constraints.maxHeight);
        final trayMaxHeight = math.min(320.0, viewportSize.height * 0.38);

        return Stack(
          fit: StackFit.expand,
          children: [
            // Edge-to-edge camera preview + tap-to-focus & pinch-to-zoom.
            GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTapUp: (d) => _handlePreviewTapUp(d, viewportSize),
              onScaleStart: _handleScaleStart,
              onScaleUpdate: _handleScaleUpdate,
              child: _ocrSource.buildPreviewWidget(
                key: const ValueKey('scanner_preview_view'),
              ),
            ),

            // Top gradient scrim for legible overlay controls.
            Positioned(
              left: 0,
              right: 0,
              top: 0,
              height: 112,
              child: IgnorePointer(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [
                        Colors.black.withValues(alpha: 0.72),
                        Colors.transparent,
                      ],
                    ),
                  ),
                ),
              ),
            ),

            // Tappable bounding boxes for names currently in frame.
            for (final group in boxGroups)
              ..._buildBoundingBoxOverlays(group, viewportSize),

            // Tap-to-focus reticle indicator.
            if (_focusReticleOffset != null)
              Positioned(
                left: _focusReticleOffset!.dx - 26,
                top: _focusReticleOffset!.dy - 26,
                child: IgnorePointer(
                  child: Container(
                    width: 52,
                    height: 52,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      border: Border.all(
                        color: _kHighlightTeal,
                        width: 2,
                      ),
                    ),
                  ),
                ),
              ),

            // Top controls bar.
            Positioned(
              left: 0,
              right: 0,
              top: 0,
              child: SafeArea(
                bottom: false,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(8, 8, 8, 4),
                  child: Row(
                    children: [
                      _OverlayIconButton(
                        key: const ValueKey('scanner_close_button'),
                        tooltip: 'Close scanner',
                        icon: Icons.arrow_back,
                        onPressed: () => Navigator.of(context).pop(),
                      ),
                      const SizedBox(width: 6),
                      _OverlayPillButton(
                        key: const ValueKey('scanner_scope_toggle'),
                        icon: _binomialsOnly
                            ? Icons.filter_alt
                            : Icons.filter_alt_off_outlined,
                        label: _binomialsOnly ? 'Species only' : 'All taxa',
                        isActive: _binomialsOnly,
                        onPressed: _toggleScope,
                      ),
                      const SizedBox(width: 6),
                      _OverlayPillButton(
                        key: const ValueKey('scanner_freeze_button'),
                        icon: _isFrozen
                            ? Icons.play_circle_fill
                            : Icons.pause_circle_outline,
                        label: _isFrozen ? 'Frozen' : 'Freeze',
                        isActive: _isFrozen,
                        onPressed: () => unawaited(_toggleFreeze()),
                      ),
                      const Spacer(),
                      _OverlayIconButton(
                        key: const ValueKey('scanner_torch_button'),
                        tooltip: _isTorchOn ? 'Turn off flash' : 'Turn on flash',
                        icon: _isTorchOn ? Icons.flash_on : Icons.flash_off,
                        isActive: _isTorchOn,
                        onPressed: () => unawaited(_toggleTorch()),
                      ),
                    ],
                  ),
                ),
              ),
            ),

            // Stabilized bottom results tray.
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              child: SafeArea(
                top: false,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
                  child: _buildResultsTray(theme, maxHeight: trayMaxHeight),
                ),
              ),
            ),
          ],
        );
      },
    );
  }

  List<Widget> _buildBoundingBoxOverlays(
    List<TrackedScannedTaxon> group,
    Size viewportSize,
  ) {
    final primary = group.first;
    final box = primary.box!;
    final left = (box.left * viewportSize.width)
        .clamp(0.0, math.max(0.0, viewportSize.width - 24.0))
        .toDouble();
    final top = (box.top * viewportSize.height)
        .clamp(0.0, math.max(0.0, viewportSize.height - 24.0))
        .toDouble();
    final width = math.max(24.0, box.width * viewportSize.width);
    final height = math.max(22.0, box.height * viewportSize.height);
    final label = group.length > 1
        ? '${primary.match.scientificName} (${group.length})'
        : primary.match.scientificName;
    final labelTop = math.max(4.0, top - 24.0);

    return [
      Positioned(
        left: left,
        top: top,
        width: width,
        height: height,
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            key: ValueKey('scanner_box_${primary.match.taxId}'),
            borderRadius: BorderRadius.circular(6),
            onTap: () => unawaited(_handleBoxTap(group)),
            child: Ink(
              decoration: BoxDecoration(
                color: _kHighlightTeal.withValues(alpha: 0.16),
                borderRadius: BorderRadius.circular(6),
                border: Border.all(color: _kHighlightTeal, width: 2),
              ),
            ),
          ),
        ),
      ),
      Positioned(
        left: left,
        top: labelTop,
        child: GestureDetector(
          onTap: () => unawaited(_handleBoxTap(group)),
          child: Container(
            constraints: BoxConstraints(
              maxWidth: math.max(120.0, viewportSize.width - left - 12.0),
            ),
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
            decoration: BoxDecoration(
              color: Colors.black.withValues(alpha: 0.8),
              borderRadius: BorderRadius.circular(4),
              border: Border.all(
                color: _kHighlightTeal.withValues(alpha: 0.7),
                width: 1,
              ),
            ),
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: Colors.white,
                fontSize: 11,
                fontWeight: FontWeight.w600,
                fontStyle: isItalicizedBiologicalRank(primary.match.rank)
                    ? FontStyle.italic
                    : FontStyle.normal,
              ),
            ),
          ),
        ),
      ),
    ];
  }

  Widget _buildResultsTray(ThemeData theme, {required double maxHeight}) {
    final count = _trackedTaxa.length;
    final String statusText;
    if (count == 0) {
      statusText = _isFrozen
          ? 'Paused — no Latin names captured'
          : 'Point camera at any Latin scientific name...';
    } else if (_isFrozen) {
      statusText =
          'Frozen — $count ${count == 1 ? 'name' : 'names'} captured';
    } else {
      statusText =
          '$count Latin ${count == 1 ? 'name' : 'names'} detected — tap to open';
    }

    return Material(
      color: theme.colorScheme.surface.withValues(alpha: 0.94),
      elevation: 6,
      borderRadius: BorderRadius.circular(18),
      clipBehavior: Clip.antiAlias,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: maxHeight),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 10, 8, 8),
              child: Row(
                children: [
                  Icon(
                    _isFrozen
                        ? Icons.pause_circle_filled
                        : count > 0
                            ? Icons.biotech_outlined
                            : Icons.center_focus_weak,
                    size: 18,
                    color: count > 0
                        ? theme.colorScheme.primary
                        : theme.colorScheme.onSurfaceVariant,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      statusText,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.labelLarge?.copyWith(
                        color: count > 0
                            ? theme.colorScheme.onSurface
                            : theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                  if (count > 0)
                    TextButton(
                      key: const ValueKey('scanner_clear_button'),
                      style: TextButton.styleFrom(
                        visualDensity: VisualDensity.compact,
                      ),
                      onPressed: _clearResults,
                      child: const Text('Clear'),
                    ),
                ],
              ),
            ),
            if (count > 0) ...[
              const Divider(height: 1),
              Flexible(
                child: ListView.separated(
                  shrinkWrap: true,
                  padding: const EdgeInsets.symmetric(vertical: 4),
                  itemCount: _trackedTaxa.length,
                  separatorBuilder: (_, _) => const Divider(height: 1),
                  itemBuilder: (context, index) {
                    final item = _trackedTaxa[index];
                    return _DetectedTaxonTile(
                      item: item,
                      onTap: () => _selectTaxon(item.match.taxId),
                      onLocateInTree: () => _selectTaxon(
                        item.match.taxId,
                        locateInTreeOnly: true,
                      ),
                    );
                  },
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _DetectedTaxonTile extends StatelessWidget {
  const _DetectedTaxonTile({
    required this.item,
    required this.onTap,
    required this.onLocateInTree,
  });

  final TrackedScannedTaxon item;
  final VoidCallback onTap;
  final VoidCallback onLocateInTree;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final match = item.match;
    final isSynonym = match.matchedName.trim().toLowerCase() !=
        match.scientificName.trim().toLowerCase();
    final titleText = isSynonym
        ? '${match.matchedName} -> ${match.scientificName}'
        : match.scientificName;

    final subtitleParts = <String>[
      if (match.disambiguatingClade != null &&
          match.disambiguatingClade!.isNotEmpty)
        match.disambiguatingClade!,
      if (match.rank != 'no rank') match.rank,
      if (match.disambiguatingClade == null &&
          match.parentName != null &&
          match.parentName!.isNotEmpty)
        match.parentName!,
      if (match.isFuzzyMatch) 'OCR-corrected',
    ];

    return ListTile(
      key: ValueKey('scanner_match_${match.taxId}'),
      dense: true,
      contentPadding: const EdgeInsets.fromLTRB(16, 2, 6, 2),
      leading: Icon(
        item.isCurrentlyInFrame
            ? Icons.visibility_outlined
            : Icons.history_toggle_off,
        size: 18,
        color: item.isCurrentlyInFrame
            ? theme.colorScheme.primary
            : theme.colorScheme.onSurfaceVariant,
      ),
      title: Text(
        titleText,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: theme.textTheme.titleSmall?.copyWith(
          fontWeight: FontWeight.w600,
          fontStyle: isItalicizedBiologicalRank(match.rank)
              ? FontStyle.italic
              : FontStyle.normal,
        ),
      ),
      subtitle: subtitleParts.isNotEmpty
          ? Text(
              subtitleParts.join(' • '),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            )
          : null,
      trailing: IconButton(
        key: ValueKey('scanner_locate_${match.taxId}'),
        tooltip: 'Locate in tree',
        icon: const Icon(Icons.account_tree_outlined, size: 20),
        onPressed: onLocateInTree,
      ),
      onTap: onTap,
    );
  }
}

class _OverlayIconButton extends StatelessWidget {
  const _OverlayIconButton({
    super.key,
    required this.tooltip,
    required this.icon,
    required this.onPressed,
    this.isActive = false,
  });

  final String tooltip;
  final IconData icon;
  final VoidCallback onPressed;
  final bool isActive;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: isActive
          ? const Color(0xFF0F766E)
          : Colors.black.withValues(alpha: 0.55),
      shape: const CircleBorder(),
      clipBehavior: Clip.antiAlias,
      child: IconButton(
        tooltip: tooltip,
        color: Colors.white,
        icon: Icon(icon),
        onPressed: onPressed,
      ),
    );
  }
}

class _OverlayPillButton extends StatelessWidget {
  const _OverlayPillButton({
    super.key,
    required this.icon,
    required this.label,
    required this.isActive,
    required this.onPressed,
  });

  final IconData icon;
  final String label;
  final bool isActive;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: isActive
          ? const Color(0xFF0F766E)
          : Colors.black.withValues(alpha: 0.55),
      shape: StadiumBorder(
        side: BorderSide(
          color: isActive
              ? const Color(0xFF2DD4BF)
              : Colors.white.withValues(alpha: 0.25),
        ),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onPressed,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 16, color: Colors.white),
              const SizedBox(width: 5),
              Text(
                label,
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
