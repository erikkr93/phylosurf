import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

/// Wraps a nested horizontal+vertical desktop tree viewport to enable:
/// 1. True 2D mouse grab-to-pan (left-click drag with 7px slop, middle-click
///    drag with 2px slop, and Space+left-drag with 2px slop) while keeping
///    `ListView.builder` virtualization, normal single/double clicks, and
///    macOS Ctrl+Click context menus intact.
/// 2. True 2D diagonal trackpad panning (`PointerPanZoomUpdateEvent`) with
///    native macOS fling momentum (`MacOSScrollViewFlingVelocityTracker`) and
///    bounce, without competing against inner 1D `Scrollable`s or cancelling
///    momentum on pure pinch/rotate gestures.
/// 3. Dual-axis `PointerScrollEvent` support (e.g., Magic Mouse / tilt-wheel)
///    so horizontal deltas are preserved alongside vertical scrolling.
class TreePanSurface extends StatefulWidget {
  const TreePanSurface({
    super.key,
    required this.verticalController,
    required this.horizontalController,
    required this.isDesktop,
    required this.leftDragEnabled,
    required this.child,
    this.onManualPan,
    this.onSpacePanUsed,
  });

  final ScrollController verticalController;
  final ScrollController horizontalController;
  final bool isDesktop;
  final bool leftDragEnabled;
  final VoidCallback? onManualPan;
  final VoidCallback? onSpacePanUsed;
  final Widget child;

  @override
  State<TreePanSurface> createState() => _TreePanSurfaceState();
}

class _TreePanSurfaceState extends State<TreePanSurface> {
  Drag? _mouseVerticalDrag;
  Drag? _mouseHorizontalDrag;
  Drag? _trackpadVerticalDrag;
  Drag? _trackpadHorizontalDrag;
  int? _trackpadPointer;
  VelocityTracker? _trackpadVelocityTracker;
  Offset _trackpadStartGlobalPosition = Offset.zero;
  bool _trackpadHasMoved = false;
  bool _isMousePanning = false;
  bool _isSpaceHeld = false;
  late final AppLifecycleListener _lifecycleListener;

  bool get _isMac => !kIsWeb && defaultTargetPlatform == TargetPlatform.macOS;

  @override
  void initState() {
    super.initState();
    HardwareKeyboard.instance.addHandler(_handleHardwareKey);
    _lifecycleListener = AppLifecycleListener(
      onInactive: _handleWindowBlur,
      onHide: _handleWindowBlur,
      onPause: _handleWindowBlur,
    );
  }

  @override
  void didUpdateWidget(covariant TreePanSurface oldWidget) {
    super.didUpdateWidget(oldWidget);
    final leftDesktop = !widget.isDesktop && oldWidget.isDesktop;
    final controllersChanged =
        widget.verticalController != oldWidget.verticalController ||
        widget.horizontalController != oldWidget.horizontalController;
    if (leftDesktop || controllersChanged) {
      _cancelMouseDrags();
      _cancelTrackpadDrags();
      _isMousePanning = false;
      _isSpaceHeld = false;
    }
  }

  @override
  void dispose() {
    _lifecycleListener.dispose();
    HardwareKeyboard.instance.removeHandler(_handleHardwareKey);
    _cancelMouseDrags();
    _cancelTrackpadDrags();
    super.dispose();
  }

  void _handleWindowBlur() {
    _cancelMouseDrags();
    _cancelTrackpadDrags();
    if (mounted && (_isMousePanning || _isSpaceHeld)) {
      setState(() {
        _isMousePanning = false;
        _isSpaceHeld = false;
      });
    } else {
      _isMousePanning = false;
      _isSpaceHeld = false;
    }
  }

  bool _isEditableTextFocused() {
    final primary = FocusManager.instance.primaryFocus;
    final ctx = primary?.context;
    if (ctx == null) return false;
    if (ctx.widget is EditableText) return true;
    return ctx.findAncestorWidgetOfExactType<EditableText>() != null;
  }

  bool _handleHardwareKey(KeyEvent event) {
    if (event.logicalKey != LogicalKeyboardKey.space) return false;
    if (event is KeyUpEvent) {
      if (_isSpaceHeld) {
        if (mounted) {
          setState(() => _isSpaceHeld = false);
        } else {
          _isSpaceHeld = false;
        }
      }
      return false;
    }
    if (!widget.isDesktop) return false;
    if (event is KeyDownEvent) {
      if (!_isSpaceHeld && !_isEditableTextFocused()) {
        setState(() => _isSpaceHeld = true);
      }
    }
    return false;
  }

  void _cancelMouseDrags() {
    _mouseVerticalDrag?.cancel();
    _mouseVerticalDrag = null;
    _mouseHorizontalDrag?.cancel();
    _mouseHorizontalDrag = null;
  }

  void _cancelTrackpadDrags() {
    _trackpadPointer = null;
    _trackpadVerticalDrag?.cancel();
    _trackpadVerticalDrag = null;
    _trackpadHorizontalDrag?.cancel();
    _trackpadHorizontalDrag = null;
    _trackpadVelocityTracker = null;
    _trackpadHasMoved = false;
  }

  void _handleMousePanStart(Offset globalPosition) {
    _cancelMouseDrags();
    widget.onManualPan?.call();
    if (_isSpaceHeld) {
      widget.onSpacePanUsed?.call();
    }

    final startDetails = DragStartDetails(
      globalPosition: globalPosition,
      kind: PointerDeviceKind.mouse,
    );

    if (widget.verticalController.hasClients) {
      _mouseVerticalDrag = widget.verticalController.position.drag(
        startDetails,
        () => _mouseVerticalDrag = null,
      );
    }
    if (widget.horizontalController.hasClients) {
      _mouseHorizontalDrag = widget.horizontalController.position.drag(
        startDetails,
        () => _mouseHorizontalDrag = null,
      );
    }
    if (mounted && !_isMousePanning) {
      setState(() => _isMousePanning = true);
    }
  }

  void _handleMousePanUpdate(Offset delta, Offset globalPosition) {
    if (delta.dy != 0 && _mouseVerticalDrag != null) {
      _mouseVerticalDrag!.update(
        DragUpdateDetails(
          globalPosition: globalPosition,
          delta: Offset(0, delta.dy),
          primaryDelta: delta.dy,
        ),
      );
    }
    if (delta.dx != 0 && _mouseHorizontalDrag != null) {
      _mouseHorizontalDrag!.update(
        DragUpdateDetails(
          globalPosition: globalPosition,
          delta: Offset(delta.dx, 0),
          primaryDelta: delta.dx,
        ),
      );
    }
  }

  void _handleMousePanEnd(Velocity velocity) {
    // Dampen mouse-drag release momentum slightly for crisp desktop control.
    final vx = velocity.pixelsPerSecond.dx * 0.55;
    final vy = velocity.pixelsPerSecond.dy * 0.55;

    final vDrag = _mouseVerticalDrag;
    _mouseVerticalDrag = null;
    vDrag?.end(
      DragEndDetails(
        velocity: Velocity(pixelsPerSecond: Offset(0, vy)),
        primaryVelocity: vy,
      ),
    );

    final hDrag = _mouseHorizontalDrag;
    _mouseHorizontalDrag = null;
    hDrag?.end(
      DragEndDetails(
        velocity: Velocity(pixelsPerSecond: Offset(vx, 0)),
        primaryVelocity: vx,
      ),
    );

    if (mounted && _isMousePanning) {
      setState(() => _isMousePanning = false);
    }
  }

  void _handleMousePanCancel() {
    _cancelMouseDrags();
    if (mounted && _isMousePanning) {
      setState(() => _isMousePanning = false);
    }
  }

  void _handleTrackpadStart(PointerPanZoomStartEvent event) {
    if (_trackpadPointer != null && _trackpadPointer != event.pointer) {
      _cancelTrackpadDrags();
    }
    _trackpadPointer = event.pointer;
    // Defer actually starting ScrollPosition drags until the first non-zero
    // panDelta so pure pinch/rotate gestures never interrupt active momentum.
    _trackpadHasMoved = false;
    _trackpadStartGlobalPosition = event.position;
    _trackpadVelocityTracker = _isMac
        ? MacOSScrollViewFlingVelocityTracker(PointerDeviceKind.trackpad)
        : VelocityTracker.withKind(PointerDeviceKind.trackpad);
    _trackpadVelocityTracker!.addPosition(event.timeStamp, Offset.zero);
  }

  void _beginTrackpadDrags() {
    _trackpadVerticalDrag?.cancel();
    _trackpadVerticalDrag = null;
    _trackpadHorizontalDrag?.cancel();
    _trackpadHorizontalDrag = null;
    widget.onManualPan?.call();

    final startDetails = DragStartDetails(
      globalPosition: _trackpadStartGlobalPosition,
      kind: PointerDeviceKind.trackpad,
    );
    if (widget.verticalController.hasClients) {
      _trackpadVerticalDrag = widget.verticalController.position.drag(
        startDetails,
        () => _trackpadVerticalDrag = null,
      );
    }
    if (widget.horizontalController.hasClients) {
      _trackpadHorizontalDrag = widget.horizontalController.position.drag(
        startDetails,
        () => _trackpadHorizontalDrag = null,
      );
    }
  }

  void _handleTrackpadUpdate(PointerPanZoomUpdateEvent event) {
    if (event.pointer != _trackpadPointer) return;
    final delta = event.panDelta;
    if (delta == Offset.zero) {
      return;
    }

    if (!_trackpadHasMoved) {
      _trackpadHasMoved = true;
      _beginTrackpadDrags();
    }
    _trackpadVelocityTracker?.addPosition(event.timeStamp, event.pan);

    if (delta.dy != 0 && _trackpadVerticalDrag != null) {
      _trackpadVerticalDrag!.update(
        DragUpdateDetails(
          globalPosition: event.position,
          delta: Offset(0, delta.dy),
          primaryDelta: delta.dy,
        ),
      );
    }
    if (delta.dx != 0 && _trackpadHorizontalDrag != null) {
      _trackpadHorizontalDrag!.update(
        DragUpdateDetails(
          globalPosition: event.position,
          delta: Offset(delta.dx, 0),
          primaryDelta: delta.dx,
        ),
      );
    }
  }

  void _handleTrackpadEnd(PointerPanZoomEndEvent event) {
    if (event.pointer != _trackpadPointer) return;
    _trackpadPointer = null;
    final wasMoving = _trackpadHasMoved;
    final velocity = wasMoving
        ? (_trackpadVelocityTracker?.getVelocity() ?? Velocity.zero)
        : Velocity.zero;
    _trackpadHasMoved = false;
    _trackpadVelocityTracker = null;

    final vx = velocity.pixelsPerSecond.dx;
    final vy = velocity.pixelsPerSecond.dy;

    final vDrag = _trackpadVerticalDrag;
    _trackpadVerticalDrag = null;
    vDrag?.end(
      DragEndDetails(
        velocity: Velocity(pixelsPerSecond: Offset(0, vy)),
        primaryVelocity: vy,
      ),
    );

    final hDrag = _trackpadHorizontalDrag;
    _trackpadHorizontalDrag = null;
    hDrag?.end(
      DragEndDetails(
        velocity: Velocity(pixelsPerSecond: Offset(vx, 0)),
        primaryVelocity: vx,
      ),
    );
  }

  void _handlePointerCancel(PointerCancelEvent event) {
    if (event.pointer == _trackpadPointer) {
      _cancelTrackpadDrags();
    }
    if (_isMousePanning ||
        _mouseVerticalDrag != null ||
        _mouseHorizontalDrag != null) {
      _cancelMouseDrags();
      if (mounted && _isMousePanning) {
        setState(() => _isMousePanning = false);
      } else {
        _isMousePanning = false;
      }
    }
  }

  void _handlePointerSignal(PointerSignalEvent event) {
    if (event is PointerScrollInertiaCancelEvent) {
      _cancelTrackpadDrags();
      return;
    }
    if (event is! PointerScrollEvent) return;

    final isShift = HardwareKeyboard.instance.isShiftPressed &&
        event.kind == PointerDeviceKind.mouse;
    final dx = event.scrollDelta.dx;
    final dy = event.scrollDelta.dy;

    // For dual-axis PointerScrollEvents (e.g. Magic Mouse or tilt-wheel),
    // inner ListView.builder runs first in hit-test order and claims the
    // PointerSignalResolver for `dy`, silently discarding `dx`. Whenever both
    // axes have room to scroll, forward the unclaimed horizontal `dx` directly.
    if (!isShift &&
        dx != 0 &&
        dy != 0 &&
        widget.verticalController.hasClients &&
        widget.horizontalController.hasClients) {
      final vPos = widget.verticalController.position;
      final hPos = widget.horizontalController.position;
      final vTarget = (vPos.pixels + dy).clamp(
        vPos.minScrollExtent,
        vPos.maxScrollExtent,
      );
      final hTarget = (hPos.pixels + dx).clamp(
        hPos.minScrollExtent,
        hPos.maxScrollExtent,
      );
      if (vTarget != vPos.pixels && hTarget != hPos.pixels) {
        widget.onManualPan?.call();
        hPos.pointerScroll(dx);
      }
      return;
    }

    if (dx != 0 || dy != 0) {
      widget.onManualPan?.call();
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.isDesktop) {
      return widget.child;
    }

    final cursor = _isMousePanning
        ? SystemMouseCursors.grabbing
        : ((widget.leftDragEnabled || _isSpaceHeld)
            ? SystemMouseCursors.grab
            : MouseCursor.defer);

    // Exclude PointerDeviceKind.trackpad from the inner 1D Scrollables' drag
    // arena so TreePanSurface owns true 2D diagonal trackpad panning with
    // native macOS fling velocity and bounce on both axes simultaneously.
    final baseBehavior = ScrollConfiguration.of(context);
    final innerDragDevices = Set<PointerDeviceKind>.from(
      baseBehavior.dragDevices,
    )..remove(PointerDeviceKind.trackpad);

    return Listener(
      behavior: HitTestBehavior.translucent,
      onPointerSignal: _handlePointerSignal,
      onPointerPanZoomStart: _handleTrackpadStart,
      onPointerPanZoomUpdate: _handleTrackpadUpdate,
      onPointerPanZoomEnd: _handleTrackpadEnd,
      onPointerCancel: _handlePointerCancel,
      child: MouseRegion(
        cursor: cursor,
        onEnter: (_) {
          if (_isSpaceHeld &&
              !HardwareKeyboard.instance.logicalKeysPressed.contains(
                LogicalKeyboardKey.space,
              )) {
            setState(() => _isSpaceHeld = false);
          }
        },
        child: RawGestureDetector(
          behavior: HitTestBehavior.translucent,
          gestures: <Type, GestureRecognizerFactory>{
            _TreeMousePanRecognizer:
                GestureRecognizerFactoryWithHandlers<_TreeMousePanRecognizer>(
              () => _TreeMousePanRecognizer(),
              (_TreeMousePanRecognizer instance) {
                instance.leftDragEnabled = widget.leftDragEnabled;
                instance.isMacPlatform = _isMac;
                instance.isSpacePressed = () => _isSpaceHeld;
                instance.onPanStart = _handleMousePanStart;
                instance.onPanUpdate = _handleMousePanUpdate;
                instance.onPanEnd = _handleMousePanEnd;
                instance.onPanCancel = _handleMousePanCancel;
              },
            ),
          },
          child: ScrollConfiguration(
            behavior: baseBehavior.copyWith(dragDevices: innerDragDevices),
            child: widget.child,
          ),
        ),
      ),
    );
  }
}

/// Custom mouse-only 2D pan recognizer with separate slop thresholds:
/// - Left-click drag: 7.0 px slop so clicks and double-clicks never misfire.
/// - Middle-click drag or Space+left-click drag: 2.0 px slop.
/// - Rejects macOS Ctrl+Left-Click so secondary context menus work cleanly.
class _TreeMousePanRecognizer extends OneSequenceGestureRecognizer {
  static const double _leftDragSlop = 7.0;
  static const double _directPanSlop = 2.0;

  bool leftDragEnabled = true;
  bool isMacPlatform = false;
  bool Function() isSpacePressed = () => false;
  void Function(Offset globalPosition)? onPanStart;
  void Function(Offset delta, Offset globalPosition)? onPanUpdate;
  void Function(Velocity velocity)? onPanEnd;
  VoidCallback? onPanCancel;

  int? _pointer;
  Offset _startPosition = Offset.zero;
  Offset _lastPosition = Offset.zero;
  double _threshold = _leftDragSlop;
  bool _dragging = false;
  VelocityTracker? _velocityTracker;

  @override
  String get debugDescription => 'tree mouse 2d pan';

  @override
  bool isPointerAllowed(PointerDownEvent event) {
    if (event.kind != PointerDeviceKind.mouse) {
      return false;
    }
    final isMiddle = (event.buttons & kMiddleMouseButton) != 0;
    final isLeft = (event.buttons & kPrimaryMouseButton) != 0;
    if (isMiddle) {
      return true;
    }
    if (isLeft) {
      // On macOS, Ctrl+Click is secondary click (context menu), never pan.
      if (isMacPlatform && HardwareKeyboard.instance.isControlPressed) {
        return false;
      }
      if (leftDragEnabled || isSpacePressed()) {
        return true;
      }
    }
    return false;
  }

  @override
  void addAllowedPointer(PointerDownEvent event) {
    if (_pointer != null) return;
    _pointer = event.pointer;
    _startPosition = event.position;
    _lastPosition = event.position;
    _dragging = false;
    final isMiddle = (event.buttons & kMiddleMouseButton) != 0;
    _threshold =
        (isMiddle || isSpacePressed()) ? _directPanSlop : _leftDragSlop;
    _velocityTracker = VelocityTracker.withKind(event.kind);
    _velocityTracker!.addPosition(event.timeStamp, event.position);
    startTrackingPointer(event.pointer, event.transform);
  }

  @override
  void handleEvent(PointerEvent event) {
    if (event.pointer != _pointer) return;

    if (event is PointerMoveEvent) {
      _velocityTracker?.addPosition(event.timeStamp, event.position);
      if (!_dragging) {
        final travel = event.position - _startPosition;
        if (travel.distance >= _threshold) {
          _dragging = true;
          resolve(GestureDisposition.accepted);
          onPanStart?.call(_startPosition);
          onPanUpdate?.call(travel, event.position);
          _lastPosition = event.position;
        }
      } else {
        final delta = event.position - _lastPosition;
        _lastPosition = event.position;
        if (delta != Offset.zero) {
          onPanUpdate?.call(delta, event.position);
        }
      }
      return;
    }

    if (event is PointerUpEvent) {
      final wasDragging = _dragging;
      final velocity = _velocityTracker?.getVelocity() ?? Velocity.zero;
      stopTrackingPointer(event.pointer);
      _resetState();
      if (wasDragging) {
        onPanEnd?.call(velocity);
      } else {
        resolve(GestureDisposition.rejected);
      }
      return;
    }

    if (event is PointerCancelEvent) {
      final wasDragging = _dragging;
      stopTrackingPointer(event.pointer);
      _resetState();
      if (wasDragging) {
        onPanCancel?.call();
      } else {
        resolve(GestureDisposition.rejected);
      }
    }
  }

  void _resetState() {
    _pointer = null;
    _dragging = false;
    _velocityTracker = null;
  }

  @override
  void acceptGesture(int pointer) {}

  @override
  void rejectGesture(int pointer) {
    if (pointer == _pointer) {
      final wasDragging = _dragging;
      stopTrackingPointer(pointer);
      _resetState();
      if (wasDragging) {
        onPanCancel?.call();
      }
    }
  }

  @override
  void didStopTrackingLastPointer(int pointer) {
    _resetState();
  }
}
