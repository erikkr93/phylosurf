import 'dart:async';
import 'dart:collection';
import 'dart:io';

import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../utils/taxon_ipa_phonemizer.dart';
import '../utils/wav_encoder.dart';
import 'kitten_model_manager.dart';
import 'kitten_tts_worker.dart';
import 'taxon_speech_service.dart';

/// Thin testable adapter for playing synthesized in-memory WAV audio.
abstract class WavAudioPlayer {
  void setCompletionHandler(VoidCallback callback);
  Future<void> playWavBytes(Uint8List wavBytes);
  Future<void> stop();
  Future<void> dispose();
}

/// Shared `audioplayers`-backed [WavAudioPlayer] with 0 Hz idle position
/// polling, stream error recovery, and bounded two-slot `.wav` temp files on
/// Apple/Linux platforms.
class AudioPlayersWavPlayer implements WavAudioPlayer {
  AudioPlayersWavPlayer({
    this._playerFactory,
    Future<Directory> Function()? tempDirProvider,
    this._targetPlatformOverride,
  }) : _tempDirProvider = tempDirProvider ?? getTemporaryDirectory;

  final AudioPlayer Function()? _playerFactory;
  final Future<Directory> Function() _tempDirProvider;
  final TargetPlatform? _targetPlatformOverride;

  AudioPlayer? _player;
  StreamSubscription<void>? _completeSubscription;
  VoidCallback? _onComplete;
  bool _isDisposed = false;
  int _nextTempSlot = 0;
  final Set<String> _tempFilePaths = <String>{};

  bool get _usesRotatingTempFile {
    if (kIsWeb && _targetPlatformOverride == null) {
      return false;
    }
    final platform = _targetPlatformOverride ?? defaultTargetPlatform;
    return platform == TargetPlatform.macOS ||
        platform == TargetPlatform.iOS ||
        platform == TargetPlatform.linux;
  }

  AudioPlayer _ensurePlayer() {
    final existing = _player;
    if (existing != null) {
      return existing;
    }
    final player = _playerFactory != null ? _playerFactory() : AudioPlayer();
    player.positionUpdater = null;
    _player = player;
    _completeSubscription = player.onPlayerComplete.listen(
      (_) {
        if (!_isDisposed) {
          _onComplete?.call();
        }
      },
      onError: (Object _, [StackTrace? _]) {
        if (!_isDisposed) {
          _onComplete?.call();
        }
      },
    );
    return player;
  }

  @override
  void setCompletionHandler(VoidCallback callback) {
    _onComplete = callback;
  }

  @override
  Future<void> playWavBytes(Uint8List wavBytes) async {
    if (_isDisposed) return;
    final player = _ensurePlayer();
    try {
      if (_usesRotatingTempFile) {
        final tempDir = await _tempDirProvider();
        if (_isDisposed) return;
        final slot = _nextTempSlot;
        _nextTempSlot = (_nextTempSlot + 1) & 1;
        final tempFile = File(p.join(tempDir.path, 'phylosurf_tts_$slot.wav'));
        await tempFile.writeAsBytes(wavBytes, flush: true);
        _tempFilePaths.add(tempFile.path);
        if (_isDisposed) {
          await _cleanupTempFiles();
          return;
        }
        await player.play(
          DeviceFileSource(tempFile.path, mimeType: 'audio/wav'),
        );
      } else {
        await player.play(BytesSource(wavBytes, mimeType: 'audio/wav'));
      }
    } catch (_) {
      try {
        await player.stop();
      } catch (_) {}
      rethrow;
    }
  }

  @override
  Future<void> stop() async {
    final player = _player;
    if (player == null) return;
    await player.stop();
  }

  Future<void> _cleanupTempFiles() async {
    if (_tempFilePaths.isEmpty) return;
    final paths = _tempFilePaths.toList(growable: false);
    _tempFilePaths.clear();
    for (final filePath in paths) {
      try {
        final file = File(filePath);
        if (file.existsSync()) {
          await file.delete();
        }
      } catch (_) {
        // Best-effort temp file cleanup.
      }
    }
  }

  @override
  Future<void> dispose() async {
    if (_isDisposed) return;
    _isDisposed = true;
    _onComplete = null;

    final sub = _completeSubscription;
    _completeSubscription = null;
    if (sub != null) {
      try {
        await sub.cancel();
      } catch (_) {
        // Best-effort subscription cleanup.
      }
    }

    final player = _player;
    _player = null;
    if (player != null) {
      try {
        await player.dispose();
      } catch (_) {
        // Best-effort player disposal.
      }
    }

    await _cleanupTempFiles();
  }
}

/// Hybrid [TaxonSpeechService] that synthesizes scientific names locally with
/// KittenTTS (via [KittenSynthesizer]) and falls back cleanly to a platform
/// [TaxonSpeechService] (defaulting to [FlutterTtsTaxonSpeechService]) on any
/// download, synthesis, or playback failure.
class KittenTaxonSpeechService extends TaxonSpeechService {
  KittenTaxonSpeechService({
    KittenModelManager? modelManager,
    KittenModelManager Function(KittenModelSpec spec)? modelManagerFactory,
    KittenSynthesizer? synthesizer,
    WavAudioPlayer? audioPlayer,
    TaxonSpeechService? fallbackService,
    List<int> Function(String)? phonemizer,
    this._speakerId = kDefaultKittenSpeakerId,
    this._speed = kDefaultKittenSpeechSpeed,
    this._maxCacheEntries = 32,
  }) : _modelManager = modelManager ?? KittenModelManager(),
       _desiredSpec =
           (modelManager?.spec) ?? KittenModelCatalog.nanoV08Fp32,
       _modelManagerFactory =
           modelManagerFactory ?? ((spec) => KittenModelManager(spec: spec)),
       _synthesizer = synthesizer ?? KittenTtsWorker(),
       _audioPlayer = audioPlayer ?? AudioPlayersWavPlayer(),
       _fallbackService = fallbackService ?? FlutterTtsTaxonSpeechService(),
       _ownsFallbackService = fallbackService == null,
       _phonemizer = phonemizer ?? phonemizeScientificNameToKittenCodepoints {
    assert(_maxCacheEntries >= 0);
    _audioPlayer.setCompletionHandler(_handleAudioComplete);
    _fallbackService.addListener(_handleFallbackChanged);
  }

  KittenModelManager _modelManager;
  KittenModelSpec _desiredSpec;
  final KittenModelManager Function(KittenModelSpec spec) _modelManagerFactory;
  final KittenSynthesizer _synthesizer;
  final WavAudioPlayer _audioPlayer;
  final TaxonSpeechService _fallbackService;
  final bool _ownsFallbackService;
  final List<int> Function(String) _phonemizer;
  final int _speakerId;
  final double _speed;
  final int _maxCacheEntries;

  KittenModelPaths? _loadedPaths;
  int _configSeq = 0;

  KittenModelSpec get modelSpec => _desiredSpec;

  Future<int?> getCachedModelSizeBytes() =>
      _modelManager.getCachedModelSizeBytes();

  Future<void> clearCachedModel() async {
    if (_isDisposed) {
      return;
    }
    final cfgSeq = ++_configSeq;
    await stop();
    if (_isDisposed) {
      return;
    }
    _wavCache.clear();
    _loadedPaths = null;
    try {
      await _synthesizer.close();
    } catch (_) {}
    if (_isDisposed || cfgSeq != _configSeq) {
      return;
    }
    await _modelManager.deleteCachedModel();
    _safeNotifyListeners();
  }

  Future<void> switchModelSpec(KittenModelSpec spec) async {
    if (_isDisposed) {
      return;
    }
    if (_desiredSpec.id == spec.id && _modelManager.spec.id == spec.id) {
      return;
    }
    _desiredSpec = spec;
    final cfgSeq = ++_configSeq;

    if (_modelManager.spec.id != spec.id) {
      final previous = _modelManager;
      _modelManager = _modelManagerFactory(spec);
      try {
        previous.dispose();
      } catch (_) {}
    }

    await stop();
    if (_isDisposed || cfgSeq != _configSeq) {
      return;
    }

    _wavCache.clear();
    _loadedPaths = null;
    try {
      await _synthesizer.close();
    } catch (_) {}
    if (_isDisposed || cfgSeq != _configSeq) {
      return;
    }

    _safeNotifyListeners();
  }

  final LinkedHashMap<String, Uint8List> _wavCache =
      LinkedHashMap<String, Uint8List>();

  bool _isSpeaking = false;
  bool _isPreparing = false;
  double? _preparationProgress;
  String? _statusMessage;
  String? _activeScientificName;
  String? _lastError;
  bool _usingFallback = false;
  bool _isDisposed = false;
  int _requestSeq = 0;

  @override
  bool get isSpeaking =>
      _usingFallback ? _fallbackService.isSpeaking : _isSpeaking;

  @override
  bool get isPreparing => _isPreparing;

  @override
  double? get preparationProgress => _preparationProgress;

  @override
  String? get statusMessage => _statusMessage;

  @override
  String? get activeScientificName => _usingFallback
      ? _fallbackService.activeScientificName
      : _activeScientificName;

  @override
  String? get lastError =>
      _usingFallback ? (_fallbackService.lastError ?? _lastError) : _lastError;

  void _handleAudioComplete() {
    if (_isDisposed || _usingFallback || !_isSpeaking) {
      return;
    }
    _isSpeaking = false;
    _activeScientificName = null;
    _safeNotifyListeners();
  }

  void _handleFallbackChanged() {
    if (_isDisposed) {
      return;
    }
    if (_usingFallback) {
      _safeNotifyListeners();
    }
  }

  String _cacheKeyFor(String specId, String trimmedName) =>
      '$specId\u0000$trimmedName';

  Uint8List? _getCachedWav(String key) {
    final existing = _wavCache.remove(key);
    if (existing != null) {
      _wavCache[key] = existing;
    }
    return existing;
  }

  void _putCachedWav(String key, Uint8List wavBytes) {
    if (_maxCacheEntries <= 0) {
      return;
    }
    _wavCache.remove(key);
    _wavCache[key] = wavBytes;
    while (_wavCache.length > _maxCacheEntries) {
      _wavCache.remove(_wavCache.keys.first);
    }
  }

  Future<void> _stopActivePlayback() async {
    _synthesizer.cancelPending();
    final wasUsingFallback = _usingFallback;
    final wasSpeaking = _isSpeaking;
    _usingFallback = false;
    _isSpeaking = false;
    _isPreparing = false;
    _preparationProgress = null;
    _statusMessage = null;
    _activeScientificName = null;

    if (wasSpeaking) {
      try {
        await _audioPlayer.stop();
      } catch (_) {
        // Best-effort stop before starting next playback.
      }
    }
    if (wasUsingFallback || _fallbackService.isSpeaking) {
      try {
        await _fallbackService.stop();
      } catch (_) {
        // Best-effort stop of fallback TTS.
      }
    }
  }

  @override
  Future<bool> speakScientificName(String scientificName) async {
    if (_isDisposed) {
      return false;
    }

    final trimmed = scientificName.trim();
    if (trimmed.isEmpty) {
      return false;
    }

    final codepoints = _phonemizer(trimmed);
    if (codepoints.isEmpty) {
      return false;
    }

    final seq = ++_requestSeq;

    await _stopActivePlayback();
    if (_isDisposed || seq != _requestSeq) {
      return false;
    }

    final manager = _modelManager;
    final cacheKey = _cacheKeyFor(manager.spec.id, trimmed);
    final cachedWav = _getCachedWav(cacheKey);
    if (cachedWav != null) {
      _isPreparing = false;
      _preparationProgress = null;
      _statusMessage = null;
      _lastError = null;
      _usingFallback = false;
      _activeScientificName = scientificName;
      _isSpeaking = true;
      _safeNotifyListeners();

      try {
        await _audioPlayer.playWavBytes(cachedWav);
        if (_isDisposed || seq != _requestSeq) {
          try {
            await _audioPlayer.stop();
          } catch (_) {}
          return false;
        }
        return true;
      } catch (e) {
        return _fallbackAfterError(
          error: e,
          scientificName: scientificName,
          seq: seq,
        );
      }
    }

    _isPreparing = true;
    _preparationProgress = null;
    _activeScientificName = scientificName;
    _lastError = null;
    _statusMessage = 'Preparing natural voice...';
    _usingFallback = false;
    _safeNotifyListeners();

    try {
      final paths = await manager.ensureModelReady(
        onProgress: (progress) {
          if (_isDisposed || seq != _requestSeq) {
            return;
          }
          _isPreparing = true;
          _preparationProgress = progress.fraction;
          _statusMessage = progress.message;
          _safeNotifyListeners();
        },
      );
      if (_isDisposed || seq != _requestSeq) {
        return false;
      }

      if (!_synthesizer.isRunning ||
          _loadedPaths?.modelPath != paths.modelPath) {
        _loadedPaths = null;
        await _synthesizer.start(paths);
        if (_isDisposed || seq != _requestSeq) {
          return false;
        }
        _loadedPaths = paths;
      }

      _statusMessage = 'Synthesizing pronunciation...';
      _preparationProgress = null;
      _safeNotifyListeners();

      final synthesisCodepoints = withKittenTerminalPunctuation(codepoints);
      final audio = await _synthesizer.synthesize(
        phonemeCodepoints: synthesisCodepoints,
        sid: _speakerId,
        speed: _speed,
      );
      if (_isDisposed || seq != _requestSeq) {
        return false;
      }

      if (audio.samples.isEmpty || audio.sampleRate <= 0) {
        throw StateError('Empty audio generated');
      }

      final cleanedSamples = cleanTtsAudioBoundaries(
        audio.samples,
        audio.sampleRate,
      );
      final wavBytes = encodeFloat32SamplesToWav(
        cleanedSamples,
        audio.sampleRate,
        leadingSilenceMs: kDefaultTtsLeadingSilenceMs,
        trailingSilenceMs: kDefaultTtsTrailingSilenceMs,
        fadeInMs: kDefaultTtsFadeInMs,
        fadeOutMs: kDefaultTtsFadeOutMs,
      );
      _putCachedWav(cacheKey, wavBytes);

      _isPreparing = false;
      _preparationProgress = null;
      _statusMessage = null;
      _isSpeaking = true;
      _activeScientificName = scientificName;
      _safeNotifyListeners();

      await _audioPlayer.playWavBytes(wavBytes);
      if (_isDisposed || seq != _requestSeq) {
        try {
          await _audioPlayer.stop();
        } catch (_) {}
        return false;
      }
      return true;
    } catch (e) {
      return _fallbackAfterError(
        error: e,
        scientificName: scientificName,
        seq: seq,
      );
    }
  }

  Future<bool> _fallbackAfterError({
    required Object error,
    required String scientificName,
    required int seq,
  }) async {
    if (_isDisposed || seq != _requestSeq) {
      return false;
    }

    _isPreparing = false;
    _preparationProgress = null;
    _statusMessage = null;
    _isSpeaking = false;
    _activeScientificName = null;
    _lastError = '$error';
    _usingFallback = true;
    _safeNotifyListeners();

    try {
      final ok = await _fallbackService.speakScientificName(scientificName);
      if (_isDisposed || seq != _requestSeq) {
        return false;
      }
      if (!ok) {
        _usingFallback = false;
        _safeNotifyListeners();
      }
      return ok;
    } catch (fallbackError) {
      if (_isDisposed || seq != _requestSeq) {
        return false;
      }
      _usingFallback = false;
      _lastError = '$fallbackError';
      _safeNotifyListeners();
      return false;
    }
  }

  @override
  Future<void> stop() async {
    if (_isDisposed) {
      return;
    }
    final seq = ++_requestSeq;
    _synthesizer.cancelPending();
    _isPreparing = false;
    _preparationProgress = null;
    _statusMessage = null;
    _isSpeaking = false;
    _activeScientificName = null;
    _usingFallback = false;
    _safeNotifyListeners();

    try {
      await _audioPlayer.stop();
    } catch (_) {
      // Best-effort stop.
    }

    if (_isDisposed || seq != _requestSeq) {
      return;
    }

    try {
      await _fallbackService.stop();
    } catch (_) {
      // Best-effort stop.
    }
  }

  void _safeNotifyListeners() {
    if (!_isDisposed) {
      notifyListeners();
    }
  }

  @override
  void dispose() {
    if (_isDisposed) {
      return;
    }
    _isDisposed = true;
    _requestSeq++;
    _configSeq++;
    _loadedPaths = null;
    _isPreparing = false;
    _preparationProgress = null;
    _statusMessage = null;
    _isSpeaking = false;
    _activeScientificName = null;
    _usingFallback = false;

    try {
      _synthesizer.cancelPending();
    } catch (_) {}

    _fallbackService.removeListener(_handleFallbackChanged);
    if (_ownsFallbackService) {
      try {
        _fallbackService.dispose();
      } catch (_) {
        // Best-effort fallback disposal.
      }
    } else if (_fallbackService.isSpeaking) {
      try {
        unawaited(_fallbackService.stop().catchError((Object _) {}));
      } catch (_) {
        // Best-effort fallback stop.
      }
    }

    try {
      _modelManager.dispose();
    } catch (_) {
      // Best-effort model manager disposal.
    }

    try {
      unawaited(_synthesizer.close().catchError((Object _) {}));
    } catch (_) {
      // Best-effort synthesizer cleanup.
    }

    try {
      unawaited(_audioPlayer.dispose().catchError((Object _) {}));
    } catch (_) {
      // Best-effort audio player cleanup.
    }

    super.dispose();
  }
}
