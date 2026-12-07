import 'dart:async';
import 'dart:collection';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:path/path.dart' as p;
import 'package:sherpa_onnx/sherpa_onnx.dart' as sherpa_onnx;

import 'kitten_model_manager.dart';

/// Raw mono float32 PCM waveform produced by [KittenSynthesizer].
class SynthesizedAudio {
  const SynthesizedAudio({required this.samples, required this.sampleRate});

  final Float32List samples;
  final int sampleRate;
}

/// Contract for synthesizing KittenTTS audio from pre-phonemized IPA codepoints.
abstract class KittenSynthesizer {
  bool get isRunning;

  Future<void> start(KittenModelPaths paths);

  Future<SynthesizedAudio> synthesize({
    required List<int> phonemeCodepoints,
    int sid = kDefaultKittenSpeakerId,
    double speed = kDefaultKittenSpeechSpeed,
  });

  void cancelPending() {}

  Future<void> close();
}

class _WorkerEpochState {
  Future<void>? closeAckFuture;
}

/// Persistent background isolate that loads `sherpa_onnx` once and keeps
/// KittenTTS warm across pronunciation requests.
class KittenTtsWorker implements KittenSynthesizer {
  KittenTtsWorker({
    void Function(Map<String, Object?>)? workerEntryPoint,
  }) : _workerEntryPoint = workerEntryPoint ?? _kittenWorkerMain;

  final void Function(Map<String, Object?>) _workerEntryPoint;

  Isolate? _isolate;
  SendPort? _commandPort;
  SendPort? _pendingCommandPort;
  _WorkerEpochState? _epochState;
  ReceivePort? _responsePort;
  ReceivePort? _errorPort;
  ReceivePort? _exitPort;
  Completer<SendPort>? _readyCompleter;
  KittenModelPaths? _activePaths;
  KittenModelPaths? _startingPaths;
  Future<void>? _startFuture;
  Future<void>? _closeFuture;

  final Map<int, Completer<SynthesizedAudio>> _pending = {};
  int _nextRequestId = 1;
  int _lifecycleEpoch = 0;
  int _closeGeneration = 0;
  bool _isClosing = false;

  @override
  bool get isRunning => _commandPort != null && !_isClosing;

  static bool _pathsEqual(KittenModelPaths? a, KittenModelPaths? b) {
    if (identical(a, b)) return true;
    if (a == null || b == null) return false;
    return a.directory == b.directory &&
        a.modelPath == b.modelPath &&
        a.voicesPath == b.voicesPath &&
        a.tokensPath == b.tokensPath;
  }

  @override
  Future<void> start(KittenModelPaths paths) {
    if (isRunning && _pathsEqual(_activePaths, paths)) {
      return Future<void>.value();
    }
    final inFlight = _startFuture;
    if (inFlight != null && !_isClosing && _pathsEqual(_startingPaths, paths)) {
      return inFlight;
    }

    final closeGenAtCall = _closeGeneration;
    final future = _startInternal(
      paths,
      previousStart: inFlight,
      closeGenAtCall: closeGenAtCall,
    );
    _startingPaths = paths;
    _startFuture = future;
    future
        .whenComplete(() {
          if (identical(_startFuture, future)) {
            _startFuture = null;
            _startingPaths = null;
          }
        })
        .ignore();
    return future;
  }

  Future<void> _startInternal(
    KittenModelPaths paths, {
    Future<void>? previousStart,
    required int closeGenAtCall,
  }) async {
    if (previousStart != null) {
      try {
        await previousStart;
      } catch (_) {
        // Ignore prior startup failure before restarting.
      }
    }

    while (_closeFuture != null) {
      try {
        await _closeFuture;
      } catch (_) {}
    }

    if (_closeGeneration != closeGenAtCall) {
      throw StateError('KittenTTS worker closed during startup');
    }

    if (_isolate != null ||
        _commandPort != null ||
        _pendingCommandPort != null ||
        _responsePort != null) {
      await _enqueueShutdown();
      if (_closeGeneration != closeGenAtCall) {
        throw StateError('KittenTTS worker closed during startup');
      }
    }

    final epoch = ++_lifecycleEpoch;
    final epochState = _WorkerEpochState();
    _epochState = epochState;
    _isClosing = false;

    final readyCompleter = Completer<SendPort>()..future.ignore();
    _readyCompleter = readyCompleter;
    final responsePort = ReceivePort();
    final errorPort = ReceivePort();
    final exitPort = ReceivePort();

    _responsePort = responsePort;
    _errorPort = errorPort;
    _exitPort = exitPort;

    responsePort.listen((message) {
      if (epoch != _lifecycleEpoch) return;

      if (message is SendPort) {
        _pendingCommandPort = message;
        if (!readyCompleter.isCompleted) {
          readyCompleter.complete(message);
        }
        return;
      }

      if (message is Map) {
        final type = message['type'];
        if (type == 'init_error') {
          if (!readyCompleter.isCompleted) {
            readyCompleter.completeError(
              StateError(
                message['error'] as String? ??
                    'Failed to initialize KittenTTS worker',
              ),
            );
          }
          return;
        }
        if (type == 'closed') {
          responsePort.close();
          return;
        }

        final id = message['id'] as int?;
        if (id == null) return;
        final completer = _pending.remove(id);
        if (completer == null || completer.isCompleted) return;

        if (type == 'result') {
          final rawSamples = message['samples'];
          final Float32List samples;
          if (rawSamples is TransferableTypedData) {
            samples = rawSamples.materialize().asFloat32List();
          } else if (rawSamples is Float32List) {
            samples = rawSamples;
          } else {
            completer.completeError(
              StateError('Unexpected audio payload from KittenTTS worker'),
            );
            return;
          }
          final sampleRate = message['sampleRate'] as int? ?? 0;
          completer.complete(
            SynthesizedAudio(samples: samples, sampleRate: sampleRate),
          );
        } else if (type == 'error') {
          completer.completeError(
            StateError(
              message['error'] as String? ?? 'KittenTTS synthesis failed',
            ),
          );
        }
      }
    });

    errorPort.listen((dynamic message) {
      if (epoch != _lifecycleEpoch) return;
      final description = message is List && message.isNotEmpty
          ? '${message.first}'
          : '$message';
      final error = StateError('KittenTTS worker crashed: $description');
      if (!readyCompleter.isCompleted) {
        readyCompleter.completeError(error);
      }
      _failPending(error);
    });

    exitPort.listen((_) {
      if (epoch != _lifecycleEpoch) return;
      final error = StateError('KittenTTS worker isolate exited unexpectedly');
      if (!readyCompleter.isCompleted) {
        readyCompleter.completeError(error);
      }
      if (!_isClosing) {
        _commandPort = null;
        _pendingCommandPort = null;
        _activePaths = null;
        _failPending(error);
      }
    });

    Isolate? spawned;
    try {
      spawned = await Isolate.spawn<Map<String, Object?>>(
        _workerEntryPoint,
        <String, Object?>{
          'modelPath': paths.modelPath,
          'voicesPath': paths.voicesPath,
          'tokensPath': paths.tokensPath,
          'replyPort': responsePort.sendPort,
        },
        onError: errorPort.sendPort,
        onExit: exitPort.sendPort,
        debugName: 'KittenTtsWorker',
      );
      if (_isClosing ||
          epoch != _lifecycleEpoch ||
          _closeGeneration != closeGenAtCall) {
        spawned.kill(priority: Isolate.immediate);
        _disposePorts(
          responsePort: responsePort,
          errorPort: errorPort,
          exitPort: exitPort,
        );
        throw StateError('KittenTTS worker closed during startup');
      }
      _isolate = spawned;

      final commandPort = await readyCompleter.future;
      if (identical(_readyCompleter, readyCompleter)) {
        _readyCompleter = null;
      }

      if (_isClosing ||
          epoch != _lifecycleEpoch ||
          _closeGeneration != closeGenAtCall) {
        final ackFuture = epochState.closeAckFuture ??= _sendCloseWithAck(
          commandPort,
          timeout: const Duration(milliseconds: 500),
        );
        await ackFuture;
        spawned.kill(priority: Isolate.immediate);
        _disposePorts(
          responsePort: responsePort,
          errorPort: errorPort,
          exitPort: exitPort,
        );
        throw StateError('KittenTTS worker closed during startup');
      }

      _pendingCommandPort = null;
      _commandPort = commandPort;
      _activePaths = paths;
    } catch (_) {
      if (identical(_readyCompleter, readyCompleter)) {
        _readyCompleter = null;
      }
      final pendingAck = epochState.closeAckFuture;
      if (pendingAck != null) {
        try {
          await pendingAck;
        } catch (_) {}
      }
      if (epoch == _lifecycleEpoch) {
        _commandPort = null;
        _pendingCommandPort = null;
        _activePaths = null;
        _epochState = null;
        _responsePort?.close();
        _responsePort = null;
        _errorPort?.close();
        _errorPort = null;
        _exitPort?.close();
        _exitPort = null;
        final currentIsolate = _isolate ?? spawned;
        _isolate = null;
        currentIsolate?.kill(priority: Isolate.immediate);
      } else {
        spawned?.kill(priority: Isolate.immediate);
        _disposePorts(
          responsePort: responsePort,
          errorPort: errorPort,
          exitPort: exitPort,
        );
      }
      rethrow;
    }
  }

  @override
  Future<SynthesizedAudio> synthesize({
    required List<int> phonemeCodepoints,
    int sid = kDefaultKittenSpeakerId,
    double speed = kDefaultKittenSpeechSpeed,
  }) {
    final port = _commandPort;
    if (port == null || _isClosing) {
      return Future<SynthesizedAudio>.error(
        StateError('KittenTTS worker is not running'),
      );
    }
    if (phonemeCodepoints.isEmpty) {
      return Future<SynthesizedAudio>.error(
        ArgumentError.value(
          phonemeCodepoints,
          'phonemeCodepoints',
          'must not be empty',
        ),
      );
    }

    final id = _nextRequestId++;
    final completer = Completer<SynthesizedAudio>();
    _pending[id] = completer;

    port.send({
      'type': 'synthesize',
      'id': id,
      'codepoints': List<int>.from(phonemeCodepoints, growable: false),
      'sid': sid,
      'speed': speed,
    });
    return completer.future;
  }

  @override
  void cancelPending() {
    final port = _commandPort;
    if (port != null && !_isClosing) {
      try {
        port.send({'type': 'cancel_before', 'id': _nextRequestId});
      } catch (_) {
        // Best-effort worker queue cancellation.
      }
    }
    _failPending(StateError('Synthesis cancelled'));
  }

  @override
  Future<void> close() {
    _closeGeneration++;
    return _enqueueShutdown();
  }

  Future<void> _enqueueShutdown() {
    _isClosing = true;
    _lifecycleEpoch++;
    _activePaths = null;

    final ready = _readyCompleter;
    _readyCompleter = null;
    if (ready != null && !ready.isCompleted) {
      ready.completeError(
        StateError('KittenTTS worker closed during startup'),
      );
    }

    _failPending(StateError('KittenTTS worker closed'));

    final existing = _closeFuture;
    if (existing != null) {
      return existing;
    }

    late final Future<void> future;
    future = _closeInternal().whenComplete(() {
      if (identical(_closeFuture, future)) {
        _closeFuture = null;
      }
    });
    _closeFuture = future;
    return future;
  }

  Future<void> _closeInternal() async {
    final port = _commandPort ?? _pendingCommandPort;
    final epochState = _epochState;
    final isolate = _isolate;
    final responsePort = _responsePort;
    final errorPort = _errorPort;
    final exitPort = _exitPort;

    _commandPort = null;
    _pendingCommandPort = null;
    _epochState = null;
    _isolate = null;
    _responsePort = null;
    _errorPort = null;
    _exitPort = null;

    if (port != null) {
      final ackFuture = epochState != null
          ? (epochState.closeAckFuture ??= _sendCloseWithAck(
              port,
              timeout: const Duration(seconds: 2),
            ))
          : _sendCloseWithAck(port, timeout: const Duration(seconds: 2));
      await ackFuture;
    }

    responsePort?.close();
    errorPort?.close();
    exitPort?.close();
    isolate?.kill(priority: Isolate.immediate);
  }

  static Future<void> _sendCloseWithAck(
    SendPort port, {
    required Duration timeout,
  }) async {
    final done = Completer<void>();
    final ackPort = ReceivePort();
    ackPort.listen((_) {
      if (!done.isCompleted) {
        done.complete();
      }
      ackPort.close();
    });
    try {
      port.send({
        'type': 'close',
        'ackPort': ackPort.sendPort,
        'ack': ackPort.sendPort,
      });
      await done.future.timeout(
        timeout,
        onTimeout: () => ackPort.close(),
      );
    } catch (_) {
      ackPort.close();
    }
  }

  void _failPending(Object error) {
    if (_pending.isEmpty) return;
    final completers = _pending.values.toList();
    _pending.clear();
    for (final completer in completers) {
      if (!completer.isCompleted) {
        completer.completeError(error);
      }
    }
  }

  void _disposePorts({
    required ReceivePort responsePort,
    required ReceivePort errorPort,
    required ReceivePort exitPort,
  }) {
    responsePort.close();
    errorPort.close();
    exitPort.close();
  }
}

/// Shared worker isolate command loop supporting queued asynchronous synthesis,
/// `cancel_before` skipping, and deterministic `close` acknowledgement.
@visibleForTesting
void runKittenWorkerCommandLoop({
  required SendPort replyPort,
  required SynthesizedAudio Function({
    required List<int> codepoints,
    required int sid,
    required double speed,
  })
  generate,
  required void Function() onDispose,
}) {
  final commandPort = ReceivePort();
  final queue = Queue<Map<dynamic, dynamic>>();
  var cancelledBeforeId = 0;
  var drainScheduled = false;
  var isClosed = false;

  void scheduleDrain() {
    if (drainScheduled || isClosed || queue.isEmpty) {
      return;
    }
    drainScheduled = true;
    Timer.run(() {
      drainScheduled = false;
      if (isClosed) {
        queue.clear();
        return;
      }

      while (queue.isNotEmpty) {
        final next = queue.removeFirst();
        final id = next['id'] as int?;
        if (id == null || id < cancelledBeforeId) {
          continue;
        }

        try {
          final codepoints = (next['codepoints'] as List).cast<int>();
          final sid = next['sid'] as int? ?? kDefaultKittenSpeakerId;
          final speed =
              (next['speed'] as num?)?.toDouble() ?? kDefaultKittenSpeechSpeed;

          final audio = generate(
            codepoints: codepoints,
            sid: sid,
            speed: speed,
          );
          if (!isClosed) {
            replyPort.send({
              'type': 'result',
              'id': id,
              'samples': TransferableTypedData.fromList([audio.samples]),
              'sampleRate': audio.sampleRate,
            });
          }
        } catch (e) {
          if (!isClosed) {
            replyPort.send({'type': 'error', 'id': id, 'error': '$e'});
          }
        }

        // Yield back to the isolate event loop after a single inference so any
        // `cancel_before` or `close` port messages preempt remaining items.
        break;
      }

      if (!isClosed && queue.isNotEmpty) {
        scheduleDrain();
      }
    });
  }

  replyPort.send(commandPort.sendPort);

  commandPort.listen((message) {
    if (message is! Map) return;
    final type = message['type'];

    if (type == 'close') {
      isClosed = true;
      queue.clear();
      try {
        onDispose();
      } catch (_) {
        // Best-effort native release.
      }
      commandPort.close();
      final ack = (message['ackPort'] ?? message['ack']) as SendPort?;
      ack?.send(true);
      replyPort.send({'type': 'closed'});
      return;
    }

    if (type == 'cancel_before') {
      final beforeId = message['id'] as int?;
      if (beforeId != null) {
        cancelledBeforeId = math.max(cancelledBeforeId, beforeId);
        queue.removeWhere((item) {
          final itemId = item['id'] as int?;
          return itemId == null || itemId < cancelledBeforeId;
        });
      }
      return;
    }

    if (type == 'synthesize') {
      if (isClosed) return;
      final id = message['id'] as int?;
      if (id == null || id < cancelledBeforeId) {
        return;
      }
      queue.addLast(message);
      scheduleDrain();
    }
  });
}

void _kittenWorkerMain(Map<String, Object?> init) {
  final replyPort = init['replyPort'] as SendPort;
  final modelPath = init['modelPath'] as String;
  final voicesPath = init['voicesPath'] as String;
  final tokensPath = init['tokensPath'] as String;

  sherpa_onnx.OfflineTts? tts;

  try {
    if (Platform.isWindows) {
      try {
        final exeDir = File(Platform.resolvedExecutable).parent.path;
        DynamicLibrary.open(p.join(exeDir, 'onnxruntime.dll'));
      } catch (_) {
        // Best-effort preload so the app's bundled ORT DLL takes precedence
        // over C:\Windows\System32\onnxruntime.dll.
      }
    }

    sherpa_onnx.initBindings();
    tts = sherpa_onnx.OfflineTts(
      sherpa_onnx.OfflineTtsConfig(
        model: sherpa_onnx.OfflineTtsModelConfig(
          kitten: sherpa_onnx.OfflineTtsKittenModelConfig(
            model: modelPath,
            voices: voicesPath,
            tokens: tokensPath,
          ),
          numThreads: 2,
          debug: false,
          provider: 'cpu',
        ),
      ),
    );
  } catch (e) {
    replyPort.send({'type': 'init_error', 'error': '$e'});
    return;
  }

  runKittenWorkerCommandLoop(
    replyPort: replyPort,
    generate: ({
      required List<int> codepoints,
      required int sid,
      required double speed,
    }) {
      final engine = tts;
      if (engine == null) {
        throw StateError('KittenTTS engine has been freed');
      }
      final audio = engine.generateWithConfig(
        text: '',
        config: sherpa_onnx.OfflineTtsGenerationConfig(
          sid: sid,
          speed: speed,
          phonemeCodepoints: [codepoints],
        ),
      );
      return SynthesizedAudio(
        samples: audio.samples,
        sampleRate: audio.sampleRate,
      );
    },
    onDispose: () {
      tts?.free();
      tts = null;
    },
  );
}
