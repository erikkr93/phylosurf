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
    return _audio;
  }

  @override
  Future<void> close() async {
    closeCalls++;
    _running = false;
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
  });
}
