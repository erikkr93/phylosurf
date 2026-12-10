import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../scanner/ocr_models.dart';

const MethodChannel kAndroidScannerControlChannel = MethodChannel(
  'phylosurf/scanner_control',
);

const EventChannel kAndroidScannerFramesChannel = EventChannel(
  'phylosurf/scanner_frames',
);

bool get isAndroidScannerSupported =>
    !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

abstract class LiveOcrSource {
  Stream<OcrFrame> get frames;
  Future<CameraPermissionState> checkPermission();
  Future<CameraPermissionState> requestPermission();
  Future<bool> openAppSettings();
  Future<bool> setTorch(bool enabled);
  Future<void> setPaused(bool paused);
  Future<void> focusAt(double normalizedX, double normalizedY);
  Future<void> setZoomRatio(double ratio);
  Widget buildPreviewWidget({Key? key});
}

class AndroidScannerBridge implements LiveOcrSource {
  const AndroidScannerBridge({
    this.controlChannel = kAndroidScannerControlChannel,
    this.framesChannel = kAndroidScannerFramesChannel,
  });

  static const String previewViewType = 'phylosurf/scanner_preview';
  static const String controlChannelName = 'phylosurf/scanner_control';
  static const String framesChannelName = 'phylosurf/scanner_frames';

  final MethodChannel controlChannel;
  final EventChannel framesChannel;

  static CameraPermissionState parsePermissionState(String? raw) {
    switch (raw) {
      case 'granted':
        return CameraPermissionState.granted;
      case 'denied':
        return CameraPermissionState.denied;
      case 'permanentlyDenied':
        return CameraPermissionState.permanentlyDenied;
      case 'unavailable':
      default:
        return CameraPermissionState.unavailable;
    }
  }

  @override
  Stream<OcrFrame> get frames {
    if (!isAndroidScannerSupported) {
      return const Stream<OcrFrame>.empty();
    }
    return framesChannel
        .receiveBroadcastStream()
        .handleError(
          (Object? error) {},
          test: (Object? error) =>
              error is MissingPluginException || error is PlatformException,
        )
        .where((Object? event) => event is Map<Object?, Object?>)
        .map(
          (Object? event) => OcrFrame.fromMap(event! as Map<Object?, Object?>),
        );
  }

  @override
  Future<CameraPermissionState> checkPermission() async {
    if (!isAndroidScannerSupported) {
      return CameraPermissionState.unavailable;
    }
    try {
      final raw = await controlChannel.invokeMethod<String>(
        'checkCameraPermission',
      );
      return parsePermissionState(raw);
    } on MissingPluginException {
      return CameraPermissionState.unavailable;
    } on PlatformException {
      return CameraPermissionState.unavailable;
    }
  }

  @override
  Future<CameraPermissionState> requestPermission() async {
    if (!isAndroidScannerSupported) {
      return CameraPermissionState.unavailable;
    }
    try {
      final raw = await controlChannel.invokeMethod<String>(
        'requestCameraPermission',
      );
      return parsePermissionState(raw);
    } on MissingPluginException {
      return CameraPermissionState.unavailable;
    } on PlatformException {
      return CameraPermissionState.unavailable;
    }
  }

  @override
  Future<bool> openAppSettings() async {
    if (!isAndroidScannerSupported) return false;
    try {
      final opened = await controlChannel.invokeMethod<bool>(
        'openAppSettings',
      );
      return opened == true;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  @override
  Future<bool> setTorch(bool enabled) async {
    if (!isAndroidScannerSupported) return false;
    try {
      final active = await controlChannel.invokeMethod<bool>(
        'setTorch',
        <String, Object?>{'enabled': enabled},
      );
      return active == true;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  @override
  Future<void> setPaused(bool paused) async {
    if (!isAndroidScannerSupported) return;
    try {
      await controlChannel.invokeMethod<void>(
        'setPaused',
        <String, Object?>{'paused': paused},
      );
    } on MissingPluginException {
      // No native handler registered (e.g. tests or non-Android embedder).
    } on PlatformException {
      // Non-fatal camera pause error; ignore gracefully.
    }
  }

  @override
  Future<void> focusAt(double normalizedX, double normalizedY) async {
    if (!isAndroidScannerSupported) return;
    if (!normalizedX.isFinite || !normalizedY.isFinite) return;
    try {
      await controlChannel.invokeMethod<void>(
        'focusAt',
        <String, Object?>{
          'x': normalizedX.clamp(0.0, 1.0).toDouble(),
          'y': normalizedY.clamp(0.0, 1.0).toDouble(),
        },
      );
    } on MissingPluginException {
      // No native handler registered.
    } on PlatformException {
      // Non-fatal focus failure; ignore gracefully.
    }
  }

  @override
  Future<void> setZoomRatio(double ratio) async {
    if (!isAndroidScannerSupported) return;
    if (!ratio.isFinite || ratio <= 0) return;
    try {
      await controlChannel.invokeMethod<void>(
        'setZoom',
        <String, Object?>{'zoomRatio': ratio},
      );
    } on MissingPluginException {
      // No native handler registered.
    } on PlatformException {
      // Non-fatal zoom failure; ignore gracefully.
    }
  }

  @override
  Widget buildPreviewWidget({Key? key}) {
    if (!isAndroidScannerSupported) {
      return SizedBox.shrink(key: key);
    }
    return AndroidView(
      key: key,
      viewType: previewViewType,
      creationParamsCodec: const StandardMessageCodec(),
      hitTestBehavior: PlatformViewHitTestBehavior.transparent,
    );
  }
}
