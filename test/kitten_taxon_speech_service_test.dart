import 'dart:async';
import 'dart:io';

import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ncbi_taxonomy_explorer/services/kitten_model_manager.dart';
import 'package:ncbi_taxonomy_explorer/services/kitten_taxon_speech_service.dart';
import 'package:ncbi_taxonomy_explorer/services/kitten_tts_worker.dart';
import 'package:ncbi_taxonomy_explorer/services/taxon_speech_service.dart';
import 'package:ncbi_taxonomy_explorer/utils/taxon_ipa_phonemizer.dart';
import 'package:ncbi_taxonomy_explorer/utils/wav_encoder.dart';
import 'package:path/path.dart' as p;

final _samplePaths = KittenModelPaths(
  directory: '/tmp/kitten',
  modelPath: '/tmp/kitten/model.onnx',
  voicesPath: '/tmp/kitten/voices.bin',
  tokensPath: '/tmp/kitten/tokens.txt',
);

SynthesizedAudio _sampleAudio({int length = 64, int sampleRate = 24000}) {
  final samples = Float32List(length);
  for (var i = 0; i < length; i++) {
    samples[i] = (i % 8) / 16.0;
  }
  return SynthesizedAudio(samples: samples, sampleRate: sampleRate);
}

class _FakeKittenModelManager extends KittenModelManager {
  _FakeKittenModelManager({
    super.spec,
    KittenModelPaths? readyPaths,
  }) : _readyPaths = readyPaths ?? _samplePaths;

  final KittenModelPaths _readyPaths;

  int ensureCalls = 0;
  int deleteCalls = 0;
  int disposeCalls = 0;
  Object? ensureError;
  List<KittenModelProgress> progressEvents = <KittenModelProgress>[];
  Future<KittenModelPaths> Function(
    void Function(KittenModelProgress progress)? onProgress,
  )?
  onEnsureModelReady;

  @override
  Future<KittenModelPaths?> getReadyModelPaths() async => _readyPaths;

  @override
  Future<KittenModelPaths> ensureModelReady({
    void Function(KittenModelProgress progress)? onProgress,
  }) async {
    ensureCalls++;
    final handler = onEnsureModelReady;
    if (handler != null) {
      return handler(onProgress);
    }
    for (final event in progressEvents) {
      onProgress?.call(event);
    }
    if (ensureError != null) {
      throw ensureError!;
    }
    return _readyPaths;
  }

  @override
  Future<void> deleteCachedModel() async {
    deleteCalls++;
  }

  @override
  void dispose() {
    disposeCalls++;
    super.dispose();
  }
}

class _SynthesisRequest {
  const _SynthesisRequest({
    required this.codepoints,
    required this.sid,
    required this.speed,
  });

  final List<int> codepoints;
  final int sid;
  final double speed;
}

class _FakeKittenSynthesizer implements KittenSynthesizer {
  bool _running = false;
  int startCalls = 0;
  int closeCalls = 0;
  int cancelPendingCalls = 0;
  final List<KittenModelPaths> startedPaths = <KittenModelPaths>[];
  final List<_SynthesisRequest> requests = <_SynthesisRequest>[];

  Object? startError;
  Object? synthesizeError;
  Object? closeError;
  Future<void> Function(KittenModelPaths paths)? onStart;
  Future<SynthesizedAudio> Function(
    List<int> phonemeCodepoints,
    int sid,
    double speed,
  )?
  onSynthesize;

  @override
  bool get isRunning => _running;

  @override
  Future<void> start(KittenModelPaths paths) async {
    startCalls++;
    startedPaths.add(paths);
    if (startError != null) {
      throw startError!;
    }
    final handler = onStart;
    if (handler != null) {
      await handler(paths);
    }
    _running = true;
  }

  @override
  Future<SynthesizedAudio> synthesize({
    required List<int> phonemeCodepoints,
    int sid = kDefaultKittenSpeakerId,
    double speed = kDefaultKittenSpeechSpeed,
  }) async {
    requests.add(
      _SynthesisRequest(
        codepoints: List<int>.from(phonemeCodepoints),
        sid: sid,
        speed: speed,
      ),
    );
    if (synthesizeError != null) {
      throw synthesizeError!;
    }
    final handler = onSynthesize;
    if (handler != null) {
      return handler(phonemeCodepoints, sid, speed);
    }
    return _sampleAudio();
  }

  @override
  void cancelPending() {
    cancelPendingCalls++;
  }

  @override
  Future<void> close() async {
    closeCalls++;
    _running = false;
    if (closeError != null) {
      throw closeError!;
    }
  }
}

class _FakeWavAudioPlayer implements WavAudioPlayer {
  VoidCallback? onComplete;
  final List<Uint8List> playedWavBytes = <Uint8List>[];
  int stopCalls = 0;
  int disposeCalls = 0;
  Object? playError;
  Object? stopError;
  Object? disposeError;
  Future<void> Function(Uint8List wavBytes)? onPlay;
  Future<void> Function()? onStop;

  @override
  void setCompletionHandler(VoidCallback callback) {
    onComplete = callback;
  }

  @override
  Future<void> playWavBytes(Uint8List wavBytes) async {
    if (playError != null) {
      throw playError!;
    }
    final handler = onPlay;
    if (handler != null) {
      await handler(wavBytes);
    }
    playedWavBytes.add(wavBytes);
  }

  @override
  Future<void> stop() async {
    stopCalls++;
    final handler = onStop;
    if (handler != null) {
      await handler();
    }
    if (stopError != null) {
      throw stopError!;
    }
  }

  @override
  Future<void> dispose() async {
    disposeCalls++;
    if (disposeError != null) {
      throw disposeError!;
    }
  }
}

class _FakeFallbackSpeechService extends TaxonSpeechService {
  bool _isSpeaking = false;
  String? _activeScientificName;
  String? _lastError;

  final List<String> spokenNames = <String>[];
  int stopCalls = 0;
  int disposeCalls = 0;
  bool speakResult = true;

  @override
  bool get isSpeaking => _isSpeaking;

  @override
  String? get activeScientificName => _activeScientificName;

  @override
  String? get lastError => _lastError;

  @override
  Future<bool> speakScientificName(String scientificName) async {
    spokenNames.add(scientificName);
    if (!speakResult) {
      _isSpeaking = false;
      _activeScientificName = null;
      _lastError = 'Fallback failed';
      notifyListeners();
      return false;
    }
    _isSpeaking = true;
    _activeScientificName = scientificName;
    _lastError = null;
    notifyListeners();
    return true;
  }

  @override
  Future<void> stop() async {
    stopCalls++;
    _isSpeaking = false;
    _activeScientificName = null;
    notifyListeners();
  }

  void simulateCompletion() {
    _isSpeaking = false;
    _activeScientificName = null;
    notifyListeners();
  }

  @override
  void dispose() {
    disposeCalls++;
    super.dispose();
  }
}

class _FakeAudioPlayer extends Fake implements AudioPlayer {
  final StreamController<void> completeController =
      StreamController<void>.broadcast();
  bool positionUpdaterSetToNull = false;
  final List<Source> playedSources = <Source>[];
  int stopCalls = 0;
  int disposeCalls = 0;
  Object? playError;

  @override
  set positionUpdater(PositionUpdater? updater) {
    if (updater == null) {
      positionUpdaterSetToNull = true;
    }
  }

  @override
  Stream<void> get onPlayerComplete => completeController.stream;

  @override
  Future<void> play(
    Source source, {
    double? volume,
    double? balance,
    AudioContext? ctx,
    Duration? position,
    PlayerMode? mode,
  }) async {
    if (playError != null) {
      throw playError!;
    }
    playedSources.add(source);
  }

  @override
  Future<void> stop() async {
    stopCalls++;
  }

  @override
  Future<void> dispose() async {
    disposeCalls++;
    await completeController.close();
  }
}

void main() {
  group('KittenTaxonSpeechService', () {
    test(
      'prepares model with progress, synthesizes IPA codepoints, plays WAV, and resets on completion',
      () async {
        final modelManager = _FakeKittenModelManager()
          ..progressEvents = <KittenModelProgress>[
            KittenModelProgress(
              stage: KittenModelStage.downloading,
              message: 'Downloading voice model...',
              fraction: 0.25,
            ),
            KittenModelProgress(
              stage: KittenModelStage.extracting,
              message: 'Extracting voice model...',
              fraction: 0.85,
            ),
          ];
        final synthesizer = _FakeKittenSynthesizer();
        final player = _FakeWavAudioPlayer();
        final fallback = _FakeFallbackSpeechService();

        final service = KittenTaxonSpeechService(
          modelManager: modelManager,
          synthesizer: synthesizer,
          audioPlayer: player,
          fallbackService: fallback,
          phonemizer: (name) => name.codeUnits,
          speakerId: 2,
          speed: 0.9,
        );
        addTearDown(() {
          service.dispose();
          fallback.dispose();
        });

        final seenProgress = <double?>[];
        final seenStatuses = <String?>[];
        var sawPreparing = false;
        service.addListener(() {
          if (service.isPreparing) {
            sawPreparing = true;
            seenProgress.add(service.preparationProgress);
            seenStatuses.add(service.statusMessage);
          }
        });

        final ok = await service.speakScientificName('Homo sapiens');

        expect(ok, isTrue);
        expect(sawPreparing, isTrue);
        expect(seenProgress, containsAllInOrder(<double?>[0.25, 0.85]));
        expect(
          seenStatuses,
          containsAll(<String?>[
            'Downloading voice model...',
            'Extracting voice model...',
            'Synthesizing pronunciation...',
          ]),
        );

        expect(modelManager.ensureCalls, 1);
        expect(synthesizer.startCalls, 1);
        expect(synthesizer.requests, hasLength(1));
        expect(
          synthesizer.requests.single.codepoints,
          withKittenTerminalPunctuation('Homo sapiens'.codeUnits),
        );
        expect(synthesizer.requests.single.sid, 2);
        expect(synthesizer.requests.single.speed, 0.9);

        expect(player.playedWavBytes, hasLength(1));
        final wav = player.playedWavBytes.single;
        final expectedPaddingBytes =
            ((kDefaultTtsLeadingSilenceMs + kDefaultTtsTrailingSilenceMs) *
                24000 ~/
                1000) *
            2;
        expect(wav.length, greaterThan(44 + expectedPaddingBytes));
        expect(String.fromCharCodes(wav.sublist(0, 4)), 'RIFF');
        expect(String.fromCharCodes(wav.sublist(8, 12)), 'WAVE');

        expect(service.isPreparing, isFalse);
        expect(service.preparationProgress, isNull);
        expect(service.statusMessage, isNull);
        expect(service.isSpeaking, isTrue);
        expect(service.activeScientificName, 'Homo sapiens');
        expect(service.lastError, isNull);
        expect(fallback.spokenNames, isEmpty);

        player.onComplete!();
        expect(service.isSpeaking, isFalse);
        expect(service.activeScientificName, isNull);
      },
    );

    test(
      'reuses cached WAV bytes on repeat speak without re-synthesizing',
      () async {
        final modelManager = _FakeKittenModelManager();
        final synthesizer = _FakeKittenSynthesizer();
        final player = _FakeWavAudioPlayer();
        final fallback = _FakeFallbackSpeechService();

        final service = KittenTaxonSpeechService(
          modelManager: modelManager,
          synthesizer: synthesizer,
          audioPlayer: player,
          fallbackService: fallback,
          phonemizer: (name) => name.codeUnits,
        );
        addTearDown(() {
          service.dispose();
          fallback.dispose();
        });

        expect(await service.speakScientificName('Escherichia coli'), isTrue);
        expect(synthesizer.requests, hasLength(1));
        expect(synthesizer.requests.single.sid, 3);
        expect(synthesizer.requests.single.sid, kDefaultKittenSpeakerId);
        expect(synthesizer.requests.single.speed, closeTo(1.10, 1e-9));
        expect(synthesizer.requests.single.speed, kDefaultKittenSpeechSpeed);
        expect(player.playedWavBytes, hasLength(1));

        player.onComplete!();

        expect(await service.speakScientificName('Escherichia coli'), isTrue);
        expect(modelManager.ensureCalls, 1);
        expect(synthesizer.requests, hasLength(1));
        expect(player.playedWavBytes, hasLength(2));
        expect(player.playedWavBytes[1], equals(player.playedWavBytes[0]));
        expect(service.isSpeaking, isTrue);
        expect(service.activeScientificName, 'Escherichia coli');
        expect(service.isPreparing, isFalse);
      },
    );

    test(
      'calling stop during in-flight model preparation prevents stale playback',
      () async {
        final modelCompleter = Completer<KittenModelPaths>();
        final modelManager = _FakeKittenModelManager()
          ..onEnsureModelReady = (onProgress) {
            onProgress?.call(
              KittenModelProgress(
                stage: KittenModelStage.downloading,
                message: 'Downloading voice model...',
                fraction: 0.4,
              ),
            );
            return modelCompleter.future;
          };
        final synthesizer = _FakeKittenSynthesizer();
        final player = _FakeWavAudioPlayer();
        final fallback = _FakeFallbackSpeechService();

        final service = KittenTaxonSpeechService(
          modelManager: modelManager,
          synthesizer: synthesizer,
          audioPlayer: player,
          fallbackService: fallback,
          phonemizer: (name) => name.codeUnits,
        );
        addTearDown(() {
          service.dispose();
          fallback.dispose();
        });

        final speakFuture = service.speakScientificName('Quercus robur');
        await Future<void>.delayed(Duration.zero);

        expect(service.isPreparing, isTrue);
        expect(service.preparationProgress, 0.4);
        expect(service.activeScientificName, 'Quercus robur');

        await service.stop();
        expect(service.isPreparing, isFalse);
        expect(service.preparationProgress, isNull);
        expect(service.statusMessage, isNull);
        expect(service.isSpeaking, isFalse);
        expect(service.activeScientificName, isNull);
        expect(synthesizer.cancelPendingCalls, greaterThanOrEqualTo(1));

        modelCompleter.complete(_samplePaths);
        final ok = await speakFuture;

        expect(ok, isFalse);
        expect(synthesizer.startCalls, 0);
        expect(synthesizer.requests, isEmpty);
        expect(player.playedWavBytes, isEmpty);
        expect(service.isSpeaking, isFalse);
        expect(service.activeScientificName, isNull);
      },
    );

    test(
      'switching to another scientific name mid-synthesis discards stale first result',
      () async {
        final firstSynthCompleter = Completer<SynthesizedAudio>();
        final secondSynthCompleter = Completer<SynthesizedAudio>();
        var synthCount = 0;

        final modelManager = _FakeKittenModelManager();
        final synthesizer = _FakeKittenSynthesizer()
          ..onSynthesize = (codepoints, sid, speed) {
            synthCount++;
            if (synthCount == 1) {
              return firstSynthCompleter.future;
            }
            return secondSynthCompleter.future;
          };
        final player = _FakeWavAudioPlayer();
        final fallback = _FakeFallbackSpeechService();

        final service = KittenTaxonSpeechService(
          modelManager: modelManager,
          synthesizer: synthesizer,
          audioPlayer: player,
          fallbackService: fallback,
          phonemizer: (name) => name.codeUnits,
        );
        addTearDown(() {
          service.dispose();
          fallback.dispose();
        });

        final firstFuture = service.speakScientificName('Panthera leo');
        await Future<void>.delayed(Duration.zero);
        expect(synthesizer.requests, hasLength(1));

        final secondFuture = service.speakScientificName('Panthera tigris');
        await Future<void>.delayed(Duration.zero);
        expect(synthesizer.requests, hasLength(2));

        // First synthesis finishes late; its audio must be ignored.
        firstSynthCompleter.complete(_sampleAudio(length: 32));
        expect(await firstFuture, isFalse);
        expect(player.playedWavBytes, isEmpty);

        // Second synthesis completes and plays.
        secondSynthCompleter.complete(_sampleAudio(length: 96));
        expect(await secondFuture, isTrue);
        expect(player.playedWavBytes, hasLength(1));
        expect(service.isSpeaking, isTrue);
        expect(service.activeScientificName, 'Panthera tigris');
      },
    );

    test(
      'falls back cleanly to fallbackService when model download fails',
      () async {
        final modelManager = _FakeKittenModelManager()
          ..ensureError = StateError('Offline: cannot download model');
        final synthesizer = _FakeKittenSynthesizer();
        final player = _FakeWavAudioPlayer();
        final fallback = _FakeFallbackSpeechService();

        final service = KittenTaxonSpeechService(
          modelManager: modelManager,
          synthesizer: synthesizer,
          audioPlayer: player,
          fallbackService: fallback,
          phonemizer: (name) => name.codeUnits,
        );
        addTearDown(() {
          service.dispose();
          fallback.dispose();
        });

        var notifications = 0;
        service.addListener(() => notifications++);

        final ok = await service.speakScientificName('Ginkgo biloba');

        expect(ok, isTrue);
        expect(fallback.spokenNames, <String>['Ginkgo biloba']);
        expect(player.playedWavBytes, isEmpty);
        expect(service.isPreparing, isFalse);
        expect(service.isSpeaking, isTrue);
        expect(service.activeScientificName, 'Ginkgo biloba');
        expect(service.lastError, contains('Offline: cannot download model'));

        final beforeCompleteNotifications = notifications;
        fallback.simulateCompletion();
        expect(service.isSpeaking, isFalse);
        expect(service.activeScientificName, isNull);
        expect(notifications, greaterThan(beforeCompleteNotifications));
      },
    );

    test(
      'falls back cleanly to fallbackService when synthesis throws',
      () async {
        final modelManager = _FakeKittenModelManager();
        final synthesizer = _FakeKittenSynthesizer()
          ..synthesizeError = StateError('ONNX runtime failure');
        final player = _FakeWavAudioPlayer();
        final fallback = _FakeFallbackSpeechService();

        final service = KittenTaxonSpeechService(
          modelManager: modelManager,
          synthesizer: synthesizer,
          audioPlayer: player,
          fallbackService: fallback,
          phonemizer: (name) => name.codeUnits,
        );
        addTearDown(() {
          service.dispose();
          fallback.dispose();
        });

        final ok = await service.speakScientificName('Canis lupus');

        expect(ok, isTrue);
        expect(fallback.spokenNames, <String>['Canis lupus']);
        expect(player.playedWavBytes, isEmpty);
        expect(service.isPreparing, isFalse);
        expect(service.isSpeaking, isTrue);
        expect(service.activeScientificName, 'Canis lupus');
        expect(service.lastError, contains('ONNX runtime failure'));
      },
    );

    test('returns false without side effects for blank or empty phonemes', () async {
      final modelManager = _FakeKittenModelManager();
      final synthesizer = _FakeKittenSynthesizer();
      final player = _FakeWavAudioPlayer();
      final fallback = _FakeFallbackSpeechService();

      final service = KittenTaxonSpeechService(
        modelManager: modelManager,
        synthesizer: synthesizer,
        audioPlayer: player,
        fallbackService: fallback,
        phonemizer: (name) => name == '???' ? const <int>[] : name.codeUnits,
      );
      addTearDown(() {
        service.dispose();
        fallback.dispose();
      });

      expect(await service.speakScientificName('   '), isFalse);
      expect(await service.speakScientificName('???'), isFalse);
      expect(modelManager.ensureCalls, 0);
      expect(synthesizer.requests, isEmpty);
      expect(player.playedWavBytes, isEmpty);
      expect(fallback.spokenNames, isEmpty);
    });

    test(
      'dispose cleans up resources safely without throwing or notifying after dispose',
      () async {
        final modelManager = _FakeKittenModelManager();
        final synthesizer = _FakeKittenSynthesizer()
          ..closeError = StateError('Close failure');
        final player = _FakeWavAudioPlayer()
          ..disposeError = StateError('Player dispose failure');
        final fallback = _FakeFallbackSpeechService();

        final service = KittenTaxonSpeechService(
          modelManager: modelManager,
          synthesizer: synthesizer,
          audioPlayer: player,
          fallbackService: fallback,
          phonemizer: (name) => name.codeUnits,
        );
        addTearDown(fallback.dispose);

        await service.speakScientificName('Felis catus');

        var notificationsAfterDispose = 0;
        service.addListener(() => notificationsAfterDispose++);

        expect(service.dispose, returnsNormally);
        await Future<void>.delayed(Duration.zero);

        expect(modelManager.disposeCalls, 1);
        expect(synthesizer.closeCalls, 1);
        expect(player.disposeCalls, 1);
        // Injected fallback service is owned by the caller, not disposed.
        expect(fallback.disposeCalls, 0);

        // Late player and fallback callbacks must not throw or notify.
        expect(() => player.onComplete?.call(), returnsNormally);
        expect(fallback.simulateCompletion, returnsNormally);
        expect(await service.speakScientificName('Ursus arctos'), isFalse);
        await expectLater(service.stop(), completes);
        expect(notificationsAfterDispose, 0);
      },
    );

    test(
      'switchModelSpec during start(), back-to-back switchModelSpec(int8)->switchModelSpec(fp32), and clearCachedModel close synthesizer unconditionally',
      () async {
        const int8Paths = KittenModelPaths(
          directory: '/tmp/int8',
          modelPath: '/tmp/int8/model.onnx',
          voicesPath: '/tmp/int8/voices.bin',
          tokensPath: '/tmp/int8/tokens.txt',
        );
        const fp32Paths = KittenModelPaths(
          directory: '/tmp/fp32',
          modelPath: '/tmp/fp32/model.onnx',
          voicesPath: '/tmp/fp32/voices.bin',
          tokensPath: '/tmp/fp32/tokens.txt',
        );

        final createdManagers = <_FakeKittenModelManager>[];
        _FakeKittenModelManager buildManager(KittenModelSpec spec) {
          final m = _FakeKittenModelManager(
            spec: spec,
            readyPaths: spec.id == KittenModelCatalog.nanoV08Int8.id
                ? int8Paths
                : fp32Paths,
          );
          createdManagers.add(m);
          return m;
        }

        final startGate = Completer<void>();
        final startEntered = Completer<void>();
        final synthesizer = _FakeKittenSynthesizer()
          ..onStart = (paths) async {
            if (paths.modelPath == int8Paths.modelPath &&
                !startEntered.isCompleted) {
              startEntered.complete();
              await startGate.future;
            }
          };
        final player = _FakeWavAudioPlayer();
        final fallback = _FakeFallbackSpeechService();

        final initialManager = buildManager(KittenModelCatalog.nanoV08Int8);
        final service = KittenTaxonSpeechService(
          modelManager: initialManager,
          modelManagerFactory: buildManager,
          synthesizer: synthesizer,
          audioPlayer: player,
          fallbackService: fallback,
          phonemizer: (name) => name.codeUnits,
        );
        addTearDown(() {
          service.dispose();
          fallback.dispose();
        });

        // Start speaking int8 and pause inside synthesizer.start() (isRunning == false).
        final speakInt8 = service.speakScientificName('Homo sapiens');
        await startEntered.future;
        expect(synthesizer.isRunning, isFalse);

        // Switch to fp32 while start() is still loading: close() must still be called!
        await service.switchModelSpec(KittenModelCatalog.nanoV08Fp32);
        expect(synthesizer.closeCalls, 1);
        expect(service.modelSpec, KittenModelCatalog.nanoV08Fp32);

        startGate.complete();
        expect(await speakInt8, isFalse);

        // Next speak must start synthesizer with fp32Paths even if fake set _running = true!
        expect(await service.speakScientificName('Homo sapiens'), isTrue);
        expect(synthesizer.startedPaths.last.modelPath, fp32Paths.modelPath);

        // Back-to-back switchModelSpec(int8) -> switchModelSpec(fp32) while stop() is awaiting player.stop().
        final stopGate = Completer<void>();
        player.onStop = () => stopGate.future;
        final sw1 = service.switchModelSpec(KittenModelCatalog.nanoV08Int8);
        final sw2 = service.switchModelSpec(KittenModelCatalog.nanoV08Fp32);
        stopGate.complete();
        await Future.wait([sw1, sw2]);
        player.onStop = null;
        expect(service.modelSpec, KittenModelCatalog.nanoV08Fp32);

        // clearCachedModel closes synthesizer unconditionally and deletes model files.
        final closeBeforeClear = synthesizer.closeCalls;
        await service.clearCachedModel();
        expect(synthesizer.closeCalls, closeBeforeClear + 1);
        expect(createdManagers.last.deleteCalls, 1);
      },
    );

    test(
      'unawaited(stop()) notifies immediately and does not stop a newly started fallback utterance, and stop() during playWavBytes stops player on resolution',
      () async {
        final modelManager = _FakeKittenModelManager();
        final synthesizer = _FakeKittenSynthesizer();
        final player = _FakeWavAudioPlayer();
        final fallback = _FakeFallbackSpeechService();

        final service = KittenTaxonSpeechService(
          modelManager: modelManager,
          synthesizer: synthesizer,
          audioPlayer: player,
          fallbackService: fallback,
          phonemizer: (name) => name.codeUnits,
        );
        addTearDown(() {
          service.dispose();
          fallback.dispose();
        });

        // 1) Start playback, then hold player.stop() on a Completer.
        await service.speakScientificName('Amanita muscaria');
        expect(service.isSpeaking, isTrue);

        final playerStopGate = Completer<void>();
        player.onStop = () => playerStopGate.future;

        var notifiedStoppedSynchronously = false;
        service.addListener(() {
          if (!service.isSpeaking && service.activeScientificName == null) {
            notifiedStoppedSynchronously = true;
          }
        });

        final stopFuture = service.stop();
        // State cleared and notified immediately before playerStopGate completes!
        expect(service.isSpeaking, isFalse);
        expect(notifiedStoppedSynchronously, isTrue);

        // Start a new utterance (forcing fallback) before stopFuture finishes.
        modelManager.ensureError = StateError('Offline');
        final newSpeak = service.speakScientificName('Boletus edulis');
        playerStopGate.complete();
        player.onStop = null;

        await stopFuture;
        expect(await newSpeak, isTrue);
        expect(service.isSpeaking, isTrue);
        expect(service.activeScientificName, 'Boletus edulis');
        expect(fallback.stopCalls, 0);

        // 2) stop() while playWavBytes is awaiting resolution stops player immediately after playWavBytes completes.
        await service.stop();
        modelManager.ensureError = null;
        final playGate = Completer<void>();
        final enteredPlay = Completer<void>();
        player.onPlay = (_) {
          if (!enteredPlay.isCompleted) enteredPlay.complete();
          return playGate.future;
        };

        final pendingPlaySpeak = service.speakScientificName('Agaricus bisporus');
        await enteredPlay.future;
        final stopsBeforeCancel = player.stopCalls;
        await service.stop();
        final stopsAfterStop = player.stopCalls;
        expect(stopsAfterStop, stopsBeforeCancel + 1);

        playGate.complete();
        player.onPlay = null;
        expect(await pendingPlaySpeak, isFalse);
        expect(player.stopCalls, stopsAfterStop + 1);
      },
    );
  });

  group('AudioPlayersWavPlayer', () {
    test(
      'disables positionUpdater, recovers cleanly on mid-playback stream error, and rotates 2 temp .wav files on macOS/Linux',
      () async {
        final tempDir = await Directory.systemTemp.createTemp(
          'wav_player_test_',
        );
        addTearDown(() async {
          if (tempDir.existsSync()) {
            await tempDir.delete(recursive: true);
          }
        });

        final fakeUnderlying = _FakeAudioPlayer();
        final wavPlayer = AudioPlayersWavPlayer(
          playerFactory: () => fakeUnderlying,
          tempDirProvider: () async => tempDir,
          targetPlatformOverride: TargetPlatform.macOS,
        );

        var completions = 0;
        wavPlayer.setCompletionHandler(() => completions++);

        final sampleWav = Uint8List.fromList(<int>[1, 2, 3, 4, 5, 6]);
        await wavPlayer.playWavBytes(sampleWav);
        await wavPlayer.playWavBytes(sampleWav);
        await wavPlayer.playWavBytes(sampleWav);

        expect(fakeUnderlying.positionUpdaterSetToNull, isTrue);
        expect(fakeUnderlying.playedSources, hasLength(3));
        expect(
          fakeUnderlying.playedSources.every((s) => s is DeviceFileSource),
          isTrue,
        );

        // Only 2 rotating .wav files are ever created in tempDir.
        final tempWavFiles = tempDir
            .listSync()
            .whereType<File>()
            .map((f) => p.basename(f.path))
            .toSet();
        expect(tempWavFiles, <String>{
          'phylosurf_tts_0.wav',
          'phylosurf_tts_1.wav',
        });

        // Mid-playback stream error triggers completion handler without uncaught error.
        fakeUnderlying.completeController.addError(
          StateError('Native audio stream disconnected'),
        );
        await Future<void>.delayed(Duration.zero);
        expect(completions, 1);

        // Disposing cleans up both rotating temp .wav files.
        await wavPlayer.dispose();
        expect(
          File(p.join(tempDir.path, 'phylosurf_tts_0.wav')).existsSync(),
          isFalse,
        );
        expect(
          File(p.join(tempDir.path, 'phylosurf_tts_1.wav')).existsSync(),
          isFalse,
        );
      },
    );
  });
}
