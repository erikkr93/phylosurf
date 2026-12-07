import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:ncbi_taxonomy_explorer/services/kitten_model_manager.dart';
import 'package:ncbi_taxonomy_explorer/services/kitten_taxon_speech_service.dart';
import 'package:ncbi_taxonomy_explorer/services/kitten_tts_worker.dart';
import 'package:ncbi_taxonomy_explorer/services/taxon_speech_service.dart';
import 'package:ncbi_taxonomy_explorer/tts_lab/tts_lab_controller.dart';
import 'package:ncbi_taxonomy_explorer/tts_lab_main.dart';
import 'package:ncbi_taxonomy_explorer/utils/taxon_ipa_phonemizer.dart';
import 'package:ncbi_taxonomy_explorer/utils/taxon_pronunciation.dart';
import 'package:ncbi_taxonomy_explorer/utils/wav_encoder.dart';

class _FakeKittenModelManager extends KittenModelManager {
  _FakeKittenModelManager({
    required KittenModelSpec super.spec,
    this.isDownloaded = false,
    List<KittenModelProgress>? progressEvents,
  }) : _progressEvents = progressEvents ?? const <KittenModelProgress>[],
       super(cleanupObsoleteModels: false);

  bool isDownloaded;
  final List<KittenModelProgress> _progressEvents;
  int ensureCalls = 0;
  int deleteCalls = 0;
  int disposeCalls = 0;
  Object? ensureError;
  Future<KittenModelPaths> Function(
    void Function(KittenModelProgress progress)? onProgress,
  )?
  onEnsureModelReady;
  Future<void> Function()? onDeleteCachedModel;

  KittenModelPaths get fakePaths => KittenModelPaths(
    directory: '/tmp/tts_lab/${spec.id}',
    modelPath: '/tmp/tts_lab/${spec.id}/${spec.modelFileName}',
    voicesPath: '/tmp/tts_lab/${spec.id}/voices.bin',
    tokensPath: '/tmp/tts_lab/${spec.id}/tokens.txt',
  );

  @override
  Future<KittenModelPaths?> getReadyModelPaths() async {
    return isDownloaded ? fakePaths : null;
  }

  @override
  Future<KittenModelPaths> ensureModelReady({
    void Function(KittenModelProgress progress)? onProgress,
  }) async {
    ensureCalls++;
    final handler = onEnsureModelReady;
    if (handler != null) {
      return handler(onProgress);
    }
    for (final event in _progressEvents) {
      onProgress?.call(event);
    }
    if (ensureError != null) {
      throw ensureError!;
    }
    isDownloaded = true;
    onProgress?.call(
      const KittenModelProgress(
        stage: KittenModelStage.ready,
        message: 'Voice model ready.',
        fraction: 1.0,
      ),
    );
    return fakePaths;
  }

  @override
  Future<void> deleteCachedModel() async {
    deleteCalls++;
    final hook = onDeleteCachedModel;
    if (hook != null) {
      await hook();
    }
    isDownloaded = false;
  }

  @override
  void dispose() {
    disposeCalls++;
    super.dispose();
  }
}

class _RecordedSynthesis {
  const _RecordedSynthesis({
    required this.codepoints,
    required this.sid,
    required this.speed,
  });

  final List<int> codepoints;
  final int sid;
  final double speed;
}

class _FakeKittenSynthesizer implements KittenSynthesizer {
  _FakeKittenSynthesizer({SynthesizedAudio? audio})
    : _audio = audio ?? _buildSampleAudio();

  final SynthesizedAudio _audio;
  bool _running = false;
  final List<KittenModelPaths> startedPaths = <KittenModelPaths>[];
  final List<_RecordedSynthesis> requests = <_RecordedSynthesis>[];
  int closeCalls = 0;
  int cancelPendingCalls = 0;
  Future<void> Function(KittenModelPaths paths)? onStart;
  Future<SynthesizedAudio> Function(
    List<int> phonemeCodepoints,
    int sid,
    double speed,
  )?
  onSynthesize;
  Future<void> Function()? onClose;

  static SynthesizedAudio _buildSampleAudio({
    int length = 2400,
    int sampleRate = 24000,
    double peak = 0.75,
  }) {
    final samples = Float32List(length);
    if (length > 0) {
      samples[0] = -peak;
      for (var i = 1; i < length; i++) {
        samples[i] = ((i % 16) / 32.0) * peak;
      }
    }
    return SynthesizedAudio(samples: samples, sampleRate: sampleRate);
  }

  @override
  bool get isRunning => _running;

  @override
  Future<void> start(KittenModelPaths paths) async {
    startedPaths.add(paths);
    final hook = onStart;
    if (hook != null) {
      await hook(paths);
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
      _RecordedSynthesis(
        codepoints: List<int>.from(phonemeCodepoints),
        sid: sid,
        speed: speed,
      ),
    );
    final hook = onSynthesize;
    if (hook != null) {
      return hook(phonemeCodepoints, sid, speed);
    }
    return _audio;
  }

  @override
  void cancelPending() {
    cancelPendingCalls++;
  }

  @override
  Future<void> close() async {
    closeCalls++;
    _running = false;
    final hook = onClose;
    if (hook != null) {
      await hook();
    }
  }
}

class _FakeWavAudioPlayer implements WavAudioPlayer {
  VoidCallback? onComplete;
  final List<Uint8List> playedWavBytes = <Uint8List>[];
  int stopCalls = 0;
  int disposeCalls = 0;

  @override
  void setCompletionHandler(VoidCallback callback) {
    onComplete = callback;
  }

  @override
  Future<void> playWavBytes(Uint8List wavBytes) async {
    playedWavBytes.add(wavBytes);
  }

  @override
  Future<void> stop() async {
    stopCalls++;
  }

  @override
  Future<void> dispose() async {
    disposeCalls++;
  }
}

class _FakeOsSpeechService extends TaxonSpeechService {
  final List<String> spoken = <String>[];
  int stopCalls = 0;
  bool _isSpeaking = false;
  String? _activeScientificName;
  String? _lastError;

  @override
  bool get isSpeaking => _isSpeaking;

  @override
  String? get activeScientificName => _activeScientificName;

  @override
  String? get lastError => _lastError;

  @override
  Future<bool> speakScientificName(String scientificName) async {
    spoken.add(scientificName);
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
}

void main() {
  group('TtsLabController', () {
    test(
      'pasting text updates autoIpa, fallbackText, and effectiveCodepoints',
      () {
        final synth = _FakeKittenSynthesizer();
        final player = _FakeWavAudioPlayer();
        final osSpeech = _FakeOsSpeechService();
        final controller = TtsLabController(
          managerFactory: (spec) => _FakeKittenModelManager(spec: spec),
          synthesizer: synth,
          audioPlayer: player,
          osFallbackService: osSpeech,
        );
        addTearDown(() {
          controller.dispose();
          osSpeech.dispose();
        });

        expect(controller.inputText, 'Schizophyllum commune');
        expect(controller.speakerId, 3);
        expect(controller.speakerId, kDefaultKittenSpeakerId);
        expect(
          controller.autoIpa,
          phonemizeScientificNameToKittenIpa('Schizophyllum commune'),
        );

        controller.setInputText('Homo sapiens');

        final expectedIpa = phonemizeScientificNameToKittenIpa('Homo sapiens');
        final expectedFallback = formatScientificNameForAnglicizedTts(
          'Homo sapiens',
        );
        expect(controller.autoIpa, expectedIpa);
        expect(controller.fallbackText, expectedFallback);
        expect(controller.effectiveIpa, expectedIpa);
        expect(controller.effectiveCodepoints, expectedIpa.runes.toList());
      },
    );

    test(
      'custom IPA override feeds custom codepoints and flags invalid chars',
      () async {
        final synth = _FakeKittenSynthesizer();
        final player = _FakeWavAudioPlayer();
        final osSpeech = _FakeOsSpeechService();
        final controller = TtsLabController(
          managerFactory: (spec) =>
              _FakeKittenModelManager(spec: spec, isDownloaded: true),
          synthesizer: synth,
          audioPlayer: player,
          osFallbackService: osSpeech,
        );
        addTearDown(() {
          controller.dispose();
          osSpeech.dispose();
        });

        controller.setInputText('Homo sapiens');
        final auto = controller.autoIpa;

        // Toggling ON with empty customIpa pre-fills from autoIpa.
        controller.setUseCustomIpa(true);
        expect(controller.customIpa, auto);
        expect(controller.invalidCustomIpaChars, isEmpty);

        // Inject invalid non-KittenTTS characters (including duplicates).
        controller.setCustomIpa('hˈoʊmoʊ#9@#');
        expect(controller.invalidCustomIpaChars, ['#', '9', '@']);
        expect(controller.effectiveIpa, 'hˈoʊmoʊ');
        expect(controller.effectiveCodepoints, 'hˈoʊmoʊ'.runes.toList());

        // Manually pasted untrained ligatures (ʧ/ʤ) normalize to trained tʃ/dʒ.
        controller.setCustomIpa('ʧiːz ʤʌmp');
        expect(controller.invalidCustomIpaChars, isEmpty);
        expect(controller.effectiveIpa, 'tʃiːz dʒʌmp');
        expect(controller.effectiveCodepoints, 'tʃiːz dʒʌmp'.runes.toList());

        controller.setCustomIpa('hˈoʊmoʊ#9@#');

        final ok = await controller.synthesizeAndPlay(
          KittenModelCatalog.microV08,
        );
        expect(ok, isTrue);
        expect(synth.requests, hasLength(1));
        expect(
          synth.requests.single.codepoints,
          withKittenTerminalPunctuation('hˈoʊmoʊ'.runes.toList()),
        );

        controller.syncCustomIpaFromAuto();
        expect(controller.customIpa, auto);
        expect(controller.invalidCustomIpaChars, isEmpty);

        controller.setUseCustomIpa(false);
        expect(controller.effectiveIpa, auto);
      },
    );

    test(
      'synthesizeAndPlay downloads, synthesizes with params, records telemetry, and resets on completion',
      () async {
        final managers = <String, _FakeKittenModelManager>{};
        final synth = _FakeKittenSynthesizer();
        final player = _FakeWavAudioPlayer();
        final osSpeech = _FakeOsSpeechService();

        final controller = TtsLabController(
          managerFactory: (spec) {
            final manager = _FakeKittenModelManager(
              spec: spec,
              isDownloaded: false,
              progressEvents: const [
                KittenModelProgress(
                  stage: KittenModelStage.downloading,
                  message: 'Downloading voice model...',
                  fraction: 0.45,
                ),
                KittenModelProgress(
                  stage: KittenModelStage.extracting,
                  message: 'Extracting voice model files...',
                  fraction: 0.9,
                ),
              ],
            );
            managers[spec.id] = manager;
            return manager;
          },
          synthesizer: synth,
          audioPlayer: player,
          osFallbackService: osSpeech,
        );
        addTearDown(() {
          controller.dispose();
          osSpeech.dispose();
        });

        await controller.init();
        final spec = KittenModelCatalog.nanoV08Fp32;
        expect(controller.stateFor(spec.id).isDownloaded, isFalse);

        expect(controller.speed, closeTo(1.10, 1e-9));
        expect(controller.speed, kDefaultKittenSpeechSpeed);
        controller.setInputText('Basidiomycota');
        controller.setSpeakerId(5);
        controller.setSpeed(1.20);

        final expectedIpa = controller.effectiveIpa;
        final expectedCodepoints = controller.effectiveCodepoints;

        final played = await controller.synthesizeAndPlay(spec);
        expect(played, isTrue);

        expect(managers[spec.id]!.ensureCalls, 1);
        expect(synth.startedPaths, hasLength(1));
        expect(synth.startedPaths.single.directory, contains(spec.id));

        expect(synth.requests, hasLength(1));
        expect(
          synth.requests.single.codepoints,
          withKittenTerminalPunctuation(expectedCodepoints),
        );
        expect(synth.requests.single.sid, 5);
        expect(synth.requests.single.speed, closeTo(1.20, 1e-9));

        expect(player.playedWavBytes, hasLength(1));
        expect(
          String.fromCharCodes(player.playedWavBytes.single.sublist(0, 4)),
          'RIFF',
        );

        final state = controller.stateFor(spec.id);
        expect(state.isDownloaded, isTrue);
        expect(state.isDownloading, isFalse);
        expect(state.isSynthesizing, isFalse);
        expect(state.isPlaying, isTrue);
        expect(state.lastError, isNull);
        expect(state.lastLatencyMs, isNotNull);
        expect(state.lastLatencyMs, greaterThanOrEqualTo(0));
        expect(state.lastDurationSeconds, closeTo(0.10, 1e-6));
        expect(state.lastSampleRate, 24000);
        expect(state.lastPeakAmplitude, closeTo(0.75, 1e-6));
        expect(state.lastSynthesizedIpa, expectedIpa);
        expect(controller.activeModelId, spec.id);

        // Simulate playback completion.
        player.onComplete?.call();
        expect(controller.stateFor(spec.id).isPlaying, isFalse);
        expect(controller.activeModelId, isNull);
      },
    );

    test(
      'switching between two different model specs re-initializes synthesizer with new paths',
      () async {
        final synth = _FakeKittenSynthesizer();
        final player = _FakeWavAudioPlayer();
        final osSpeech = _FakeOsSpeechService();

        final controller = TtsLabController(
          managerFactory: (spec) =>
              _FakeKittenModelManager(spec: spec, isDownloaded: true),
          synthesizer: synth,
          audioPlayer: player,
          osFallbackService: osSpeech,
        );
        addTearDown(() {
          controller.dispose();
          osSpeech.dispose();
        });

        final firstSpec = KittenModelCatalog.nanoV08Int8;
        final secondSpec = KittenModelCatalog.miniV08;

        expect(await controller.synthesizeAndPlay(firstSpec), isTrue);
        expect(synth.startedPaths, hasLength(1));
        expect(synth.startedPaths[0].directory, contains(firstSpec.id));
        expect(synth.startedPaths[0].modelPath, endsWith(firstSpec.modelFileName));

        // Switching to a different model closes and restarts the synthesizer.
        expect(await controller.synthesizeAndPlay(secondSpec), isTrue);
        expect(synth.closeCalls, 1);
        expect(synth.startedPaths, hasLength(2));
        expect(synth.startedPaths[1].directory, contains(secondSpec.id));
        expect(
          synth.startedPaths[1].modelPath,
          endsWith(secondSpec.modelFileName),
        );
        expect(controller.stateFor(firstSpec.id).isPlaying, isFalse);
        expect(controller.stateFor(secondSpec.id).isPlaying, isTrue);

        // Replaying the same loaded model reuses the warm synthesizer.
        expect(await controller.synthesizeAndPlay(secondSpec), isTrue);
        expect(synth.startedPaths, hasLength(2));
      },
    );

    test(
      'deleteModel closes loaded synthesizer and OS fallback plays and stops cleanly',
      () async {
        final managers = <String, _FakeKittenModelManager>{};
        final synth = _FakeKittenSynthesizer();
        final player = _FakeWavAudioPlayer();
        final osSpeech = _FakeOsSpeechService();

        final controller = TtsLabController(
          managerFactory: (spec) {
            final manager = _FakeKittenModelManager(
              spec: spec,
              isDownloaded: spec.id == KittenModelCatalog.microV08.id,
            );
            managers[spec.id] = manager;
            return manager;
          },
          synthesizer: synth,
          audioPlayer: player,
          osFallbackService: osSpeech,
        );
        addTearDown(() {
          controller.dispose();
          osSpeech.dispose();
        });

        await controller.init();
        expect(
          controller.stateFor(KittenModelCatalog.microV08.id).isDownloaded,
          isTrue,
        );
        expect(
          controller.stateFor(KittenModelCatalog.miniV08.id).isDownloaded,
          isFalse,
        );

        await controller.synthesizeAndPlay(KittenModelCatalog.microV08);
        await controller.deleteModel(KittenModelCatalog.microV08);

        expect(managers[KittenModelCatalog.microV08.id]!.deleteCalls, 1);
        expect(synth.isRunning, isFalse);
        expect(
          controller.stateFor(KittenModelCatalog.microV08.id).isDownloaded,
          isFalse,
        );

        expect(await controller.speakWithOsFallback(), isTrue);
        expect(osSpeech.spoken, [controller.inputText]);
        expect(controller.isOsSpeaking, isTrue);

        await controller.stop();
        expect(controller.isOsSpeaking, isFalse);
      },
    );

    test(
      'boundaryCleanupEnabled toggles terminal punctuation and WAV silence padding for A/B testing',
      () async {
        final synth = _FakeKittenSynthesizer();
        final player = _FakeWavAudioPlayer();
        final osSpeech = _FakeOsSpeechService();
        final controller = TtsLabController(
          managerFactory: (spec) =>
              _FakeKittenModelManager(spec: spec, isDownloaded: true),
          synthesizer: synth,
          audioPlayer: player,
          osFallbackService: osSpeech,
        );
        addTearDown(() {
          controller.dispose();
          osSpeech.dispose();
        });

        controller.setInputText('Homo sapiens');
        final rawCodepoints = controller.effectiveCodepoints;
        expect(controller.boundaryCleanupEnabled, isTrue);

        // Default ON: appends terminal '.' and adds 80ms + 100ms silence padding.
        expect(
          await controller.synthesizeAndPlay(KittenModelCatalog.microV08),
          isTrue,
        );
        expect(
          synth.requests.last.codepoints,
          withKittenTerminalPunctuation(rawCodepoints),
        );
        final cleanedWavBytes = player.playedWavBytes.last;

        // Toggle OFF: sends raw codepoints and encodes unpadded WAV.
        controller.setBoundaryCleanupEnabled(false);
        expect(controller.boundaryCleanupEnabled, isFalse);
        expect(
          await controller.synthesizeAndPlay(KittenModelCatalog.microV08),
          isTrue,
        );
        expect(synth.requests.last.codepoints, rawCodepoints);
        final rawWavBytes = player.playedWavBytes.last;

        final expectedPaddingBytes =
            ((kDefaultTtsLeadingSilenceMs + kDefaultTtsTrailingSilenceMs) *
                24000 ~/
                1000) *
            2;
        expect(rawWavBytes.length, 44 + 2400 * 2);
        expect(
          cleanedWavBytes.length,
          rawWavBytes.length + expectedPaddingBytes,
        );
      },
    );

    test(
      'failed background download after stop() resets isDownloading and records lastError instead of wedging',
      () async {
        final downloadCompleter = Completer<KittenModelPaths>();
        final downloadStarted = Completer<void>();
        final spec = KittenModelCatalog.nanoV08Int8;

        final synth = _FakeKittenSynthesizer();
        final player = _FakeWavAudioPlayer();
        final osSpeech = _FakeOsSpeechService();
        final controller = TtsLabController(
          managerFactory: (s) {
            final m = _FakeKittenModelManager(spec: s, isDownloaded: false);
            if (s.id == spec.id) {
              m.onEnsureModelReady = (onProgress) {
                onProgress?.call(
                  const KittenModelProgress(
                    stage: KittenModelStage.downloading,
                    message: 'Downloading...',
                    fraction: 0.3,
                  ),
                );
                if (!downloadStarted.isCompleted) {
                  downloadStarted.complete();
                }
                return downloadCompleter.future;
              };
            }
            return m;
          },
          synthesizer: synth,
          audioPlayer: player,
          osFallbackService: osSpeech,
        );
        addTearDown(() {
          controller.dispose();
          osSpeech.dispose();
        });

        final playFuture = controller.synthesizeAndPlay(spec);
        await downloadStarted.future;

        // Uncached model Play immediately marks activeModelId & isAnyPlaying.
        expect(controller.activeModelId, spec.id);
        expect(controller.isAnyPlaying, isTrue);
        expect(controller.stateFor(spec.id).isDownloading, isTrue);

        // User stops playback before download finishes (seq != _playSeq).
        await controller.stop();
        expect(controller.activeModelId, isNull);
        expect(controller.isAnyPlaying, isFalse);
        expect(synth.cancelPendingCalls, greaterThanOrEqualTo(1));

        // Background download now fails: state must reset isDownloading: false!
        downloadCompleter.completeError(StateError('Connection reset'));
        expect(await playFuture, isFalse);

        final finalState = controller.stateFor(spec.id);
        expect(finalState.isDownloading, isFalse);
        expect(finalState.lastError, contains('Connection reset'));
      },
    );

    test(
      'deleteModel during in-flight synthesizer.start() closes and awaits worker before deleting model files',
      () async {
        final events = <String>[];
        final startEntered = Completer<void>();
        final startRelease = Completer<void>();
        final spec = KittenModelCatalog.microV08;

        final synth = _FakeKittenSynthesizer()
          ..onStart = (_) async {
            events.add('start_enter');
            if (!startEntered.isCompleted) {
              startEntered.complete();
            }
            await startRelease.future;
            events.add('start_exit');
          }
          ..onClose = () async {
            events.add('close');
            if (!startRelease.isCompleted) {
              startRelease.complete();
            }
          };
        final player = _FakeWavAudioPlayer();
        final osSpeech = _FakeOsSpeechService();

        final controller = TtsLabController(
          managerFactory: (s) {
            final m = _FakeKittenModelManager(spec: s, isDownloaded: true);
            if (s.id == spec.id) {
              m.onDeleteCachedModel = () async {
                events.add('delete_files');
              };
            }
            return m;
          },
          synthesizer: synth,
          audioPlayer: player,
          osFallbackService: osSpeech,
        );
        addTearDown(() {
          controller.dispose();
          osSpeech.dispose();
        });

        await controller.init();
        final playFuture = controller.synthesizeAndPlay(spec);
        await startEntered.future;
        expect(synth.isRunning, isFalse);

        await controller.deleteModel(spec);
        expect(await playFuture, isFalse);

        expect(
          events,
          containsAllInOrder(<String>[
            'start_enter',
            'close',
            'start_exit',
            'delete_files',
          ]),
        );
        expect(controller.stateFor(spec.id).isDownloaded, isFalse);
      },
    );

    test(
      'stale onPlayerComplete does not clear newly active model, and IPA getters are memoized and capped at kMaxKittenIpaRunes',
      () async {
        final secondSynthGate = Completer<SynthesizedAudio>();
        final secondSynthEntered = Completer<void>();
        var callCount = 0;

        final synth = _FakeKittenSynthesizer()
          ..onSynthesize = (_, _, _) {
            callCount++;
            if (callCount == 2) {
              if (!secondSynthEntered.isCompleted) {
                secondSynthEntered.complete();
              }
              return secondSynthGate.future;
            }
            return Future<SynthesizedAudio>.value(
              _FakeKittenSynthesizer._buildSampleAudio(),
            );
          };
        final player = _FakeWavAudioPlayer();
        final osSpeech = _FakeOsSpeechService();
        final controller = TtsLabController(
          managerFactory: (s) =>
              _FakeKittenModelManager(spec: s, isDownloaded: true),
          synthesizer: synth,
          audioPlayer: player,
          osFallbackService: osSpeech,
        );
        addTearDown(() {
          controller.dispose();
          osSpeech.dispose();
        });

        // Memoization check across non-text state changes.
        final initialAuto = controller.autoIpa;
        final initialFallback = controller.fallbackText;
        final initialCodepoints = controller.effectiveCodepoints;
        controller.setSpeed(1.25);
        controller.setSpeakerId(6);
        controller.setBoundaryCleanupEnabled(false);
        expect(identical(controller.autoIpa, initialAuto), isTrue);
        expect(identical(controller.fallbackText, initialFallback), isTrue);
        expect(
          identical(controller.effectiveCodepoints, initialCodepoints),
          isTrue,
        );

        // Custom IPA cap uses kMaxKittenIpaRunes (380).
        expect(kKittenMaxTokenCount, kMaxKittenIpaRunes);
        controller.setUseCustomIpa(true);
        controller.setCustomIpa('a' * (kMaxKittenIpaRunes + 50));
        expect(controller.effectiveCodepoints.length, kMaxKittenIpaRunes);
        controller.setUseCustomIpa(false);

        // Play first model, then start second model and fire stale onPlayerComplete.
        const firstSpec = KittenModelCatalog.nanoV08Int8;
        const secondSpec = KittenModelCatalog.miniV08;
        expect(await controller.synthesizeAndPlay(firstSpec), isTrue);
        expect(controller.activeModelId, firstSpec.id);

        final secondPlay = controller.synthesizeAndPlay(secondSpec);
        await secondSynthEntered.future;
        expect(controller.activeModelId, secondSpec.id);

        // Stale completion from firstSpec must NOT wipe secondSpec's activeModelId!
        player.onComplete?.call();
        expect(controller.activeModelId, secondSpec.id);

        secondSynthGate.complete(_FakeKittenSynthesizer._buildSampleAudio());
        expect(await secondPlay, isTrue);
        expect(controller.activeModelId, secondSpec.id);
        expect(controller.stateFor(secondSpec.id).isPlaying, isTrue);
      },
    );
  });

  group('TtsValidationLabApp widget tests', () {
    testWidgets(
      'renders all 6 model cards, presets, IPA inspector, controls, and OS fallback without overflow on 1200x800',
      (WidgetTester tester) async {
        tester.view.physicalSize = const Size(1200, 800);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        final synth = _FakeKittenSynthesizer();
        final player = _FakeWavAudioPlayer();
        final osSpeech = _FakeOsSpeechService();
        final controller = TtsLabController(
          managerFactory: (spec) => _FakeKittenModelManager(
            spec: spec,
            isDownloaded: spec.id == KittenModelCatalog.microV08.id,
          ),
          synthesizer: synth,
          audioPlayer: player,
          osFallbackService: osSpeech,
        );
        addTearDown(() {
          controller.dispose();
          osSpeech.dispose();
        });

        await tester.pumpWidget(TtsValidationLabApp(controller: controller));
        await tester.pumpAndSettle();

        expect(tester.takeException(), isNull);
        expect(find.text('PhyloSurf TTS Validation Lab'), findsOneWidget);

        // All 6 KittenTTS models from catalog are rendered.
        expect(KittenModelCatalog.all, hasLength(6));
        for (final spec in KittenModelCatalog.all) {
          expect(
            find.byKey(ValueKey('model_card_${spec.id}')),
            findsOneWidget,
          );
          expect(find.text(spec.displayName), findsOneWidget);
        }

        // All presets are rendered as ActionChips.
        for (final preset in kTtsLabPresets) {
          expect(find.widgetWithText(ActionChip, preset), findsOneWidget);
        }

        // IPA inspector, boundary cleanup toggle, speaker dropdown, speed slider, and OS fallback card.
        expect(find.text(controller.autoIpa), findsOneWidget);
        expect(
          find.byKey(const ValueKey('tts_lab_boundary_cleanup_switch')),
          findsOneWidget,
        );
        expect(find.byKey(const ValueKey('tts_lab_speaker_dropdown')), findsOneWidget);
        expect(find.byKey(const ValueKey('tts_lab_speed_slider')), findsOneWidget);
        expect(find.byType(Slider), findsOneWidget);
        expect(find.text('OS Native Baseline (flutter_tts)'), findsOneWidget);
        expect(find.text('Play OS Voice'), findsOneWidget);

        // Tapping a preset chip updates the input text and IPA.
        await tester.tap(find.widgetWithText(ActionChip, 'Homo sapiens'));
        await tester.pumpAndSettle();
        expect(controller.inputText, 'Homo sapiens');
        expect(find.text(controller.autoIpa), findsOneWidget);

        // Enabling custom IPA override shows editor and invalid char warning.
        final overrideSwitch = find.widgetWithText(
          SwitchListTile,
          'Override IPA manually',
        );
        await tester.ensureVisible(overrideSwitch);
        await tester.tap(overrideSwitch);
        await tester.pumpAndSettle();
        final customIpaField = find.byKey(
          const ValueKey('tts_lab_custom_ipa_field'),
        );
        expect(customIpaField, findsOneWidget);
        await tester.ensureVisible(customIpaField);
        await tester.enterText(customIpaField, 'hˈoʊmoʊ#9');
        await tester.pumpAndSettle();
        expect(
          find.textContaining('Unsupported KittenTTS characters'),
          findsOneWidget,
        );
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'clicking Play on uncached model shows Stop immediately, and TtsValidationLabPage handles controller swap in didUpdateWidget',
      (WidgetTester tester) async {
        tester.view.physicalSize = const Size(1200, 800);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        final downloadGate = Completer<KittenModelPaths>();
        final synthA = _FakeKittenSynthesizer();
        final playerA = _FakeWavAudioPlayer();
        final osSpeechA = _FakeOsSpeechService();
        final controllerA = TtsLabController(
          managerFactory: (spec) {
            final m = _FakeKittenModelManager(spec: spec, isDownloaded: false);
            if (spec.id == KittenModelCatalog.nanoV02Fp16.id) {
              m.onEnsureModelReady = (onProgress) {
                onProgress?.call(
                  const KittenModelProgress(
                    stage: KittenModelStage.downloading,
                    message: 'Downloading...',
                    fraction: 0.2,
                  ),
                );
                return downloadGate.future;
              };
            }
            return m;
          },
          synthesizer: synthA,
          audioPlayer: playerA,
          osFallbackService: osSpeechA,
        )..setInputText('Homo sapiens');

        final synthB = _FakeKittenSynthesizer();
        final playerB = _FakeWavAudioPlayer();
        final osSpeechB = _FakeOsSpeechService();
        final controllerB = TtsLabController(
          managerFactory: (spec) =>
              _FakeKittenModelManager(spec: spec, isDownloaded: true),
          synthesizer: synthB,
          audioPlayer: playerB,
          osFallbackService: osSpeechB,
        )..setInputText('Amanita muscaria');

        addTearDown(() {
          controllerA.dispose();
          osSpeechA.dispose();
          controllerB.dispose();
          osSpeechB.dispose();
        });

        await tester.pumpWidget(TtsValidationLabApp(controller: controllerA));
        await tester.pumpAndSettle();

        expect(find.text('Homo sapiens'), findsWidgets);

        // Tap Play on uncached Nano v0.2 card -> Stop button appears immediately.
        final nanoCard = find.byKey(
          ValueKey('model_card_${KittenModelCatalog.nanoV02Fp16.id}'),
        );
        final cardPlayButton = find.descendant(
          of: nanoCard,
          matching: find.text('Play'),
        );
        await tester.ensureVisible(cardPlayButton);
        await tester.tap(cardPlayButton);
        await tester.pump();

        // Both AppBar Stop and Card Stop are rendered immediately.
        expect(find.text('Stop'), findsNWidgets(2));

        // Tap AppBar Stop to cancel queued play.
        await tester.tap(find.text('Stop').first);
        await tester.pump();
        expect(controllerA.activeModelId, isNull);

        downloadGate.complete(
          const KittenModelPaths(
            directory: '/tmp/nano',
            modelPath: '/tmp/nano/model.fp16.onnx',
            voicesPath: '/tmp/nano/voices.bin',
            tokensPath: '/tmp/nano/tokens.txt',
          ),
        );
        await tester.pumpAndSettle();

        // Swap controllerA -> controllerB via didUpdateWidget.
        await tester.pumpWidget(TtsValidationLabApp(controller: controllerB));
        await tester.pumpAndSettle();

        final inputField = tester.widget<TextField>(
          find.byKey(const ValueKey('tts_lab_input_field')),
        );
        expect(inputField.controller?.text, 'Amanita muscaria');

        // Mutating detached controllerA no longer affects widget state.
        controllerA.setInputText('Yersinia pestis');
        await tester.pump();
        expect(inputField.controller?.text, 'Amanita muscaria');
        expect(tester.takeException(), isNull);
      },
    );
  });
}
