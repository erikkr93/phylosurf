import 'dart:async';

import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/foundation.dart';

import '../services/kitten_model_manager.dart';
import '../services/kitten_taxon_speech_service.dart';
import '../services/kitten_tts_worker.dart';
import '../services/taxon_speech_service.dart';
import '../utils/taxon_ipa_phonemizer.dart';
import '../utils/taxon_pronunciation.dart';
import '../utils/wav_encoder.dart';

/// Maximum IPA token/rune length accepted by KittenTTS models.
const int kKittenMaxTokenCount = 380;

/// Human-readable speaker labels corresponding to KittenTTS speaker IDs `0..7`.
const List<String> kKittenSpeakerLabels = [
  '0: Voice 2 (Male)',
  '1: Voice 2 (Female)',
  '2: Voice 3 (Male)',
  '3: Voice 3 (Female)',
  '4: Voice 4 (Male)',
  '5: Voice 4 (Female)',
  '6: Voice 5 (Male)',
  '7: Voice 5 (Female)',
];

/// Diverse biological names for quick side-by-side pronunciation validation.
const List<String> kTtsLabPresets = [
  'Schizophyllum commune',
  'Homo sapiens',
  'Basidiomycota',
  'Amanita muscaria',
  'Penicillium chrysogenum',
  'Aspergillus niger',
  'Pseudomonadota',
  'Yersinia pestis',
  'Anguilla anguilla',
  'Escherichia coli K-12',
];

const Object _unset = Object();

/// Per-model download, synthesis, playback, and telemetry state in the TTS lab.
class ModelLabState {
  const ModelLabState({
    this.isDownloaded = false,
    this.isDownloading = false,
    this.downloadProgress,
    this.statusMessage,
    this.isSynthesizing = false,
    this.isPlaying = false,
    this.lastError,
    this.lastLatencyMs,
    this.lastDurationSeconds,
    this.lastSampleRate,
    this.lastPeakAmplitude,
    this.lastSynthesizedIpa,
  });

  final bool isDownloaded;
  final bool isDownloading;
  final double? downloadProgress;
  final String? statusMessage;
  final bool isSynthesizing;
  final bool isPlaying;
  final String? lastError;
  final int? lastLatencyMs;
  final double? lastDurationSeconds;
  final int? lastSampleRate;
  final double? lastPeakAmplitude;
  final String? lastSynthesizedIpa;

  ModelLabState copyWith({
    bool? isDownloaded,
    bool? isDownloading,
    Object? downloadProgress = _unset,
    Object? statusMessage = _unset,
    bool? isSynthesizing,
    bool? isPlaying,
    Object? lastError = _unset,
    Object? lastLatencyMs = _unset,
    Object? lastDurationSeconds = _unset,
    Object? lastSampleRate = _unset,
    Object? lastPeakAmplitude = _unset,
    Object? lastSynthesizedIpa = _unset,
  }) {
    return ModelLabState(
      isDownloaded: isDownloaded ?? this.isDownloaded,
      isDownloading: isDownloading ?? this.isDownloading,
      downloadProgress: identical(downloadProgress, _unset)
          ? this.downloadProgress
          : downloadProgress as double?,
      statusMessage: identical(statusMessage, _unset)
          ? this.statusMessage
          : statusMessage as String?,
      isSynthesizing: isSynthesizing ?? this.isSynthesizing,
      isPlaying: isPlaying ?? this.isPlaying,
      lastError: identical(lastError, _unset)
          ? this.lastError
          : lastError as String?,
      lastLatencyMs: identical(lastLatencyMs, _unset)
          ? this.lastLatencyMs
          : lastLatencyMs as int?,
      lastDurationSeconds: identical(lastDurationSeconds, _unset)
          ? this.lastDurationSeconds
          : lastDurationSeconds as double?,
      lastSampleRate: identical(lastSampleRate, _unset)
          ? this.lastSampleRate
          : lastSampleRate as int?,
      lastPeakAmplitude: identical(lastPeakAmplitude, _unset)
          ? this.lastPeakAmplitude
          : lastPeakAmplitude as double?,
      lastSynthesizedIpa: identical(lastSynthesizedIpa, _unset)
          ? this.lastSynthesizedIpa
          : lastSynthesizedIpa as String?,
    );
  }
}

class _LabAudioPlayersWavPlayer implements WavAudioPlayer {
  AudioPlayer? _player;
  StreamSubscription<void>? _completeSubscription;
  VoidCallback? _onComplete;
  bool _isDisposed = false;

  AudioPlayer _ensurePlayer() {
    final existing = _player;
    if (existing != null) {
      return existing;
    }
    final player = AudioPlayer();
    _player = player;
    _completeSubscription = player.onPlayerComplete.listen((_) {
      if (!_isDisposed) {
        _onComplete?.call();
      }
    });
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
    await player.play(BytesSource(wavBytes, mimeType: 'audio/wav'));
  }

  @override
  Future<void> stop() async {
    final player = _player;
    if (player == null) return;
    await player.stop();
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
  }
}

/// Controller for the standalone PhyloSurf KittenTTS Validation Lab.
class TtsLabController extends ChangeNotifier {
  TtsLabController({
    List<KittenModelSpec>? models,
    KittenModelManager Function(KittenModelSpec spec)? managerFactory,
    KittenSynthesizer? synthesizer,
    WavAudioPlayer? audioPlayer,
    TaxonSpeechService? osFallbackService,
  }) : _models = List<KittenModelSpec>.unmodifiable(
         models ?? KittenModelCatalog.all,
       ),
       _managerFactory =
           managerFactory ??
           ((spec) =>
               KittenModelManager(spec: spec, cleanupObsoleteModels: false)),
       _synthesizer = synthesizer ?? KittenTtsWorker(),
       _audioPlayer = audioPlayer ?? _LabAudioPlayersWavPlayer(),
       _osFallbackService = osFallbackService ?? FlutterTtsTaxonSpeechService(),
       _ownsOsFallbackService = osFallbackService == null {
    for (final spec in _models) {
      _states[spec.id] = const ModelLabState();
    }
    _audioPlayer.setCompletionHandler(_handleAudioComplete);
    _osFallbackService.addListener(_handleOsFallbackChanged);
  }

  final List<KittenModelSpec> _models;
  final KittenModelManager Function(KittenModelSpec spec) _managerFactory;
  final KittenSynthesizer _synthesizer;
  final WavAudioPlayer _audioPlayer;
  final TaxonSpeechService _osFallbackService;
  final bool _ownsOsFallbackService;

  final Map<String, KittenModelManager> _managers =
      <String, KittenModelManager>{};
  final Map<String, ModelLabState> _states = <String, ModelLabState>{};

  String _inputText = 'Schizophyllum commune';
  bool _useCustomIpa = false;
  String _customIpa = '';
  bool _boundaryCleanupEnabled = true;
  int _speakerId = kDefaultKittenSpeakerId;
  double _speed = kDefaultKittenSpeechSpeed;

  String? _activeModelId;
  String? _loadedModelId;
  int _playSeq = 0;
  bool _isDisposed = false;

  List<KittenModelSpec> get models => _models;
  String get inputText => _inputText;
  bool get useCustomIpa => _useCustomIpa;
  String get customIpa => _customIpa;
  bool get boundaryCleanupEnabled => _boundaryCleanupEnabled;
  int get speakerId => _speakerId;
  double get speed => _speed;

  String get autoIpa => phonemizeScientificNameToKittenIpa(_inputText);

  String get fallbackText => formatScientificNameForAnglicizedTts(_inputText);

  String get effectiveIpa {
    if (!_useCustomIpa) {
      return autoIpa;
    }
    final normalized = normalizeKittenIpaAffricates(_customIpa);
    final validRunes = normalized.runes
        .where(kKittenValidTokenCodepoints.contains)
        .toList(growable: false);
    final trimmed = String.fromCharCodes(validRunes).trim();
    final trimmedRunes = trimmed.runes.toList(growable: false);
    if (trimmedRunes.length <= kKittenMaxTokenCount) {
      return trimmed;
    }
    return String.fromCharCodes(
      trimmedRunes.take(kKittenMaxTokenCount),
    ).trim();
  }

  List<int> get effectiveCodepoints =>
      effectiveIpa.runes.toList(growable: false);

  List<String> get invalidCustomIpaChars {
    if (!_useCustomIpa) {
      return const <String>[];
    }
    final invalid = <String>{};
    for (final rune in _customIpa.runes) {
      if (!kKittenValidTokenCodepoints.contains(rune)) {
        invalid.add(String.fromCharCode(rune));
      }
    }
    return invalid.toList(growable: false);
  }

  bool get isOsSpeaking => _osFallbackService.isSpeaking;
  String? get osLastError => _osFallbackService.lastError;
  String? get activeModelId => _activeModelId;

  bool get isAnyPlaying =>
      isOsSpeaking ||
      _states.values.any((state) => state.isPlaying || state.isSynthesizing);

  ModelLabState stateFor(String modelId) =>
      _states[modelId] ?? const ModelLabState();

  KittenModelManager _managerFor(KittenModelSpec spec) {
    return _managers.putIfAbsent(spec.id, () => _managerFactory(spec));
  }

  /// Checks disk cache availability for all configured models.
  Future<void> init() async {
    if (_isDisposed) return;
    await Future.wait(
      _models.map((spec) async {
        try {
          final paths = await _managerFor(spec).getReadyModelPaths();
          if (_isDisposed) return;
          _states[spec.id] = stateFor(
            spec.id,
          ).copyWith(isDownloaded: paths != null);
        } catch (e) {
          if (_isDisposed) return;
          _states[spec.id] = stateFor(spec.id).copyWith(lastError: '$e');
        }
      }),
    );
    _safeNotifyListeners();
  }

  void setInputText(String value) {
    if (_inputText == value) return;
    _inputText = value;
    _safeNotifyListeners();
  }

  void setUseCustomIpa(bool value) {
    if (_useCustomIpa == value) return;
    _useCustomIpa = value;
    if (value && _customIpa.trim().isEmpty) {
      _customIpa = autoIpa;
    }
    _safeNotifyListeners();
  }

  void setCustomIpa(String value) {
    if (_customIpa == value) return;
    _customIpa = value;
    _safeNotifyListeners();
  }

  void syncCustomIpaFromAuto() {
    _customIpa = autoIpa;
    _safeNotifyListeners();
  }

  void setSpeakerId(int sid) {
    final clamped = sid.clamp(0, 7);
    if (_speakerId == clamped) return;
    _speakerId = clamped;
    _safeNotifyListeners();
  }

  void setSpeed(double value) {
    final clamped = value.clamp(0.5, 1.5).toDouble();
    if (_speed == clamped) return;
    _speed = clamped;
    _safeNotifyListeners();
  }

  void setBoundaryCleanupEnabled(bool value) {
    if (_boundaryCleanupEnabled == value) return;
    _boundaryCleanupEnabled = value;
    _safeNotifyListeners();
  }

  Future<void> downloadModel(KittenModelSpec spec) async {
    if (_isDisposed) return;
    if (stateFor(spec.id).isDownloading) return;

    _updateState(
      spec.id,
      (s) => s.copyWith(
        isDownloading: true,
        downloadProgress: null,
        statusMessage: 'Preparing download...',
        lastError: null,
      ),
    );

    try {
      await _managerFor(spec).ensureModelReady(
        onProgress: (progress) {
          if (_isDisposed) return;
          _updateState(
            spec.id,
            (s) => s.copyWith(
              isDownloading: progress.stage != KittenModelStage.ready,
              downloadProgress: progress.fraction,
              statusMessage: progress.message,
              isDownloaded:
                  s.isDownloaded || progress.stage == KittenModelStage.ready,
            ),
          );
        },
      );
      if (_isDisposed) return;
      _updateState(
        spec.id,
        (s) => s.copyWith(
          isDownloaded: true,
          isDownloading: false,
          downloadProgress: null,
          statusMessage: null,
          lastError: null,
        ),
      );
    } catch (e) {
      if (_isDisposed) return;
      _updateState(
        spec.id,
        (s) => s.copyWith(
          isDownloading: false,
          downloadProgress: null,
          statusMessage: null,
          lastError: '$e',
        ),
      );
    }
  }

  Future<void> deleteModel(KittenModelSpec spec) async {
    if (_isDisposed) return;
    final current = stateFor(spec.id);
    if (current.isDownloading) return;

    if (_activeModelId == spec.id ||
        current.isPlaying ||
        current.isSynthesizing) {
      await stop();
      if (_isDisposed) return;
    }

    if (_loadedModelId == spec.id) {
      _loadedModelId = null;
      try {
        await _synthesizer.close();
      } catch (_) {
        // Best-effort worker close before deleting model files.
      }
      if (_isDisposed) return;
    }

    try {
      await _managerFor(spec).deleteCachedModel();
      if (_isDisposed) return;
      _updateState(
        spec.id,
        (s) => s.copyWith(
          isDownloaded: false,
          isDownloading: false,
          downloadProgress: null,
          statusMessage: null,
          isSynthesizing: false,
          isPlaying: false,
          lastError: null,
        ),
      );
    } catch (e) {
      if (_isDisposed) return;
      _updateState(spec.id, (s) => s.copyWith(lastError: '$e'));
    }
  }

  Future<bool> synthesizeAndPlay(KittenModelSpec spec) async {
    if (_isDisposed) return false;

    final ipa = effectiveIpa;
    final codepoints = ipa.runes.toList(growable: false);
    if (codepoints.isEmpty) {
      _updateState(
        spec.id,
        (s) => s.copyWith(
          lastError: 'No valid KittenTTS IPA tokens to synthesize.',
        ),
      );
      return false;
    }

    final sid = _speakerId;
    final speed = _speed;
    final applyBoundaryCleanup = _boundaryCleanupEnabled;
    final seq = ++_playSeq;

    await _stopPlaybackInternal(notify: false);
    if (_isDisposed || seq != _playSeq) {
      return false;
    }

    _activeModelId = spec.id;
    final alreadyDownloaded = stateFor(spec.id).isDownloaded;
    _updateState(
      spec.id,
      (s) => s.copyWith(
        isDownloading: !alreadyDownloaded,
        downloadProgress: null,
        isSynthesizing: alreadyDownloaded,
        isPlaying: false,
        statusMessage: alreadyDownloaded
            ? 'Loading ${spec.displayName}...'
            : 'Checking ${spec.displayName}...',
        lastError: null,
      ),
    );

    try {
      final paths = await _managerFor(spec).ensureModelReady(
        onProgress: (progress) {
          if (_isDisposed) return;
          final isStillActive = seq == _playSeq;
          final isTransferring =
              progress.stage == KittenModelStage.downloading ||
              progress.stage == KittenModelStage.extracting;
          _updateState(
            spec.id,
            (s) => s.copyWith(
              isDownloaded:
                  s.isDownloaded || progress.stage == KittenModelStage.ready,
              isDownloading:
                  isTransferring ||
                  (!s.isDownloaded && progress.stage != KittenModelStage.ready),
              downloadProgress: progress.fraction,
              isSynthesizing:
                  isStillActive &&
                  !isTransferring &&
                  progress.stage == KittenModelStage.ready,
              statusMessage: isStillActive || isTransferring
                  ? progress.message
                  : s.statusMessage,
            ),
          );
        },
      );

      if (_isDisposed) return false;

      if (seq != _playSeq) {
        _updateState(
          spec.id,
          (s) => s.copyWith(
            isDownloaded: true,
            isDownloading: false,
            downloadProgress: null,
            isSynthesizing: false,
            statusMessage: null,
          ),
        );
        return false;
      }

      _updateState(
        spec.id,
        (s) => s.copyWith(
          isDownloaded: true,
          isDownloading: false,
          downloadProgress: null,
          isSynthesizing: true,
          statusMessage: _loadedModelId == spec.id && _synthesizer.isRunning
              ? 'Synthesizing...'
              : 'Loading ${spec.displayName}...',
          lastError: null,
        ),
      );

      if (!_synthesizer.isRunning || _loadedModelId != spec.id) {
        if (_synthesizer.isRunning) {
          try {
            await _synthesizer.close();
          } catch (_) {
            // Best-effort close before switching models.
          }
          _loadedModelId = null;
          if (_isDisposed || seq != _playSeq) {
            return false;
          }
        }
        await _synthesizer.start(paths);
        if (_isDisposed || seq != _playSeq) {
          return false;
        }
        _loadedModelId = spec.id;
      }

      _updateState(
        spec.id,
        (s) => s.copyWith(
          isSynthesizing: true,
          statusMessage: 'Synthesizing...',
        ),
      );

      final synthesisCodepoints = applyBoundaryCleanup
          ? withKittenTerminalPunctuation(codepoints)
          : codepoints;

      final stopwatch = Stopwatch()..start();
      final audio = await _synthesizer.synthesize(
        phonemeCodepoints: synthesisCodepoints,
        sid: sid,
        speed: speed,
      );
      stopwatch.stop();

      if (_isDisposed || seq != _playSeq) {
        return false;
      }

      if (audio.samples.isEmpty || audio.sampleRate <= 0) {
        throw StateError('KittenTTS generated empty audio.');
      }

      final processedSamples = applyBoundaryCleanup
          ? cleanTtsAudioBoundaries(audio.samples, audio.sampleRate)
          : audio.samples;

      var peakAmplitude = 0.0;
      for (final sample in processedSamples) {
        final absValue = sample.abs().toDouble();
        if (!absValue.isNaN && absValue > peakAmplitude) {
          peakAmplitude = absValue;
        }
      }

      final durationSeconds = processedSamples.length / audio.sampleRate;
      final wavBytes = applyBoundaryCleanup
          ? encodeFloat32SamplesToWav(
              processedSamples,
              audio.sampleRate,
              leadingSilenceMs: kDefaultTtsLeadingSilenceMs,
              trailingSilenceMs: kDefaultTtsTrailingSilenceMs,
              fadeInMs: kDefaultTtsFadeInMs,
              fadeOutMs: kDefaultTtsFadeOutMs,
            )
          : encodeFloat32SamplesToWav(processedSamples, audio.sampleRate);

      _updateState(
        spec.id,
        (s) => s.copyWith(
          isSynthesizing: false,
          isPlaying: true,
          statusMessage: null,
          lastError: null,
          lastLatencyMs: stopwatch.elapsedMilliseconds,
          lastDurationSeconds: durationSeconds,
          lastSampleRate: audio.sampleRate,
          lastPeakAmplitude: peakAmplitude,
          lastSynthesizedIpa: ipa,
        ),
      );

      await _audioPlayer.playWavBytes(wavBytes);
      if (_isDisposed || seq != _playSeq) {
        return false;
      }
      return true;
    } catch (e) {
      if (_isDisposed) return false;
      if (seq != _playSeq) {
        return false;
      }
      if (_activeModelId == spec.id) {
        _activeModelId = null;
      }
      _updateState(
        spec.id,
        (s) => s.copyWith(
          isDownloading: false,
          downloadProgress: null,
          isSynthesizing: false,
          isPlaying: false,
          statusMessage: null,
          lastError: '$e',
        ),
      );
      return false;
    }
  }

  Future<void> stop() async {
    _playSeq++;
    await _stopPlaybackInternal(notify: true);
  }

  Future<bool> speakWithOsFallback() async {
    if (_isDisposed) return false;
    if (_inputText.trim().isEmpty) return false;

    final seq = ++_playSeq;
    await _stopPlaybackInternal(notify: true);
    if (_isDisposed || seq != _playSeq) {
      return false;
    }

    try {
      return await _osFallbackService.speakScientificName(_inputText);
    } catch (_) {
      return false;
    }
  }

  Future<void> _stopPlaybackInternal({required bool notify}) async {
    _activeModelId = null;
    for (final entry in _states.entries.toList()) {
      final state = entry.value;
      if (state.isPlaying || state.isSynthesizing) {
        _states[entry.key] = state.copyWith(
          isPlaying: false,
          isSynthesizing: false,
          statusMessage: state.isDownloading ? state.statusMessage : null,
        );
      }
    }

    try {
      await _audioPlayer.stop();
    } catch (_) {
      // Best-effort audio player stop.
    }

    try {
      await _osFallbackService.stop();
    } catch (_) {
      // Best-effort OS fallback stop.
    }

    if (notify) {
      _safeNotifyListeners();
    }
  }

  void _handleAudioComplete() {
    if (_isDisposed) return;
    var changed = false;
    final activeId = _activeModelId;
    if (activeId != null) {
      final current = _states[activeId];
      if (current != null && current.isPlaying) {
        _states[activeId] = current.copyWith(isPlaying: false);
      }
      _activeModelId = null;
      changed = true;
    } else {
      for (final entry in _states.entries.toList()) {
        if (entry.value.isPlaying) {
          _states[entry.key] = entry.value.copyWith(isPlaying: false);
          changed = true;
        }
      }
    }
    if (changed) {
      _safeNotifyListeners();
    }
  }

  void _handleOsFallbackChanged() {
    if (_isDisposed) return;
    _safeNotifyListeners();
  }

  void _updateState(
    String modelId,
    ModelLabState Function(ModelLabState current) updater,
  ) {
    _states[modelId] = updater(stateFor(modelId));
    _safeNotifyListeners();
  }

  void _safeNotifyListeners() {
    if (!_isDisposed) {
      notifyListeners();
    }
  }

  @override
  void dispose() {
    if (_isDisposed) return;
    _isDisposed = true;
    _playSeq++;
    _activeModelId = null;

    _osFallbackService.removeListener(_handleOsFallbackChanged);
    if (_ownsOsFallbackService) {
      try {
        _osFallbackService.dispose();
      } catch (_) {
        // Best-effort fallback disposal.
      }
    } else if (_osFallbackService.isSpeaking) {
      try {
        unawaited(_osFallbackService.stop().catchError((Object _) {}));
      } catch (_) {
        // Best-effort fallback stop.
      }
    }

    for (final manager in _managers.values) {
      try {
        manager.dispose();
      } catch (_) {
        // Best-effort manager disposal.
      }
    }
    _managers.clear();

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
