import 'dart:async';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:ncbi_taxonomy_explorer/services/kitten_model_manager.dart';
import 'package:ncbi_taxonomy_explorer/services/kitten_tts_worker.dart';
import 'package:path/path.dart' as p;

const _pathsA = KittenModelPaths(
  directory: '/tmp/model_a',
  modelPath: '/tmp/model_a/model.onnx',
  voicesPath: '/tmp/model_a/voices.bin',
  tokensPath: '/tmp/model_a/tokens.txt',
);

const _pathsB = KittenModelPaths(
  directory: '/tmp/model_b',
  modelPath: '/tmp/model_b/model.onnx',
  voicesPath: '/tmp/model_b/voices.bin',
  tokensPath: '/tmp/model_b/tokens.txt',
);

/// Builds an isolate-safe entry point that only captures primitive values and
/// [SendPort]s so `Isolate.spawn` never captures unsendable test objects.
void Function(Map<String, Object?>) _buildControlledWorkerEntry({
  required SendPort telemetryPort,
  String? gateFilePath,
}) {
  return (Map<String, Object?> init) {
    _controlledWorkerMain(
      init,
      telemetryPort: telemetryPort,
      gateFilePath: gateFilePath,
    );
  };
}

void _controlledWorkerMain(
  Map<String, Object?> init, {
  required SendPort telemetryPort,
  required String? gateFilePath,
}) {
  final replyPort = init['replyPort'] as SendPort;
  final modelPath = init['modelPath'] as String;
  final controlPort = ReceivePort();

  telemetryPort.send(<String, Object?>{
    'event': 'spawned',
    'modelPath': modelPath,
    'controlPort': controlPort.sendPort,
  });

  SendPort? heldCloseAck;

  controlPort.listen((dynamic cmd) {
    if (cmd is! Map) return;
    final action = cmd['action'];
    if (action == 'fail_init') {
      replyPort.send(<String, Object?>{
        'type': 'init_error',
        'error': cmd['error'] ?? 'Simulated init failure',
      });
      controlPort.close();
      return;
    }

    if (action == 'release_close_ack') {
      heldCloseAck?.send(true);
      heldCloseAck = null;
      controlPort.close();
      return;
    }

    if (action == 'ready') {
      final holdCloseAck = cmd['holdCloseAck'] == true;
      if (holdCloseAck) {
        final commandPort = ReceivePort();
        replyPort.send(commandPort.sendPort);
        commandPort.listen((dynamic message) {
          if (message is Map && message['type'] == 'close') {
            telemetryPort.send(<String, Object?>{
              'event': 'disposed',
              'modelPath': modelPath,
            });
            commandPort.close();
            final ack = (message['ackPort'] ?? message['ack']) as SendPort?;
            heldCloseAck = ack;
            replyPort.send(<String, Object?>{'type': 'closed'});
          }
        });
        return;
      }

      var callIndex = 0;
      runKittenWorkerCommandLoop(
        replyPort: replyPort,
        generate: ({
          required List<int> codepoints,
          required int sid,
          required double speed,
        }) {
          callIndex++;
          telemetryPort.send(<String, Object?>{
            'event': 'generate',
            'modelPath': modelPath,
            'callIndex': callIndex,
            'codepoints': codepoints,
            'sid': sid,
            'speed': speed,
          });

          if (callIndex == 1 && gateFilePath != null) {
            telemetryPort.send(<String, Object?>{'event': 'entered_first'});
            final deadline =
                DateTime.now().add(const Duration(seconds: 3));
            while (!File(gateFilePath).existsSync() &&
                DateTime.now().isBefore(deadline)) {
              sleep(const Duration(milliseconds: 2));
            }
          }

          final samples = Float32List.fromList(
            codepoints.map((c) => (c % 16) / 16.0).toList(),
          );
          return SynthesizedAudio(samples: samples, sampleRate: 24000);
        },
          onDispose: () {
          telemetryPort.send(<String, Object?>{
            'event': 'disposed',
            'modelPath': modelPath,
          });
          controlPort.close();
        },
      );
      telemetryPort.send(<String, Object?>{'event': 'ready_sent'});
    }
  });
}

void main() {
  group('KittenTtsWorker', () {
    test(
      'close() while start() is awaiting readyCompleter rejects cleanly without deadlock and allows subsequent start()',
      () async {
        final telemetry = ReceivePort();
        addTearDown(telemetry.close);

        final spawnedEvents = <Map<String, Object?>>[];
        Completer<Map<String, Object?>> nextSpawn =
            Completer<Map<String, Object?>>();

        telemetry.listen((dynamic msg) {
          if (msg is Map && msg['event'] == 'spawned') {
            final castMsg = msg.cast<String, Object?>();
            spawnedEvents.add(castMsg);
            if (!nextSpawn.isCompleted) {
              nextSpawn.complete(castMsg);
            }
          }
        });

        final worker = KittenTtsWorker(
          workerEntryPoint: _buildControlledWorkerEntry(
            telemetryPort: telemetry.sendPort,
          ),
        );
        addTearDown(worker.close);

        // Start first worker, wait until spawned (still waiting on readyCompleter).
        final firstStart = worker.start(_pathsA);
        Object? firstStartError;
        final handledFirstStart = firstStart.catchError((Object e) {
          firstStartError = e;
        });
        await nextSpawn.future;
        expect(worker.isRunning, isFalse);

        // Close mid-startup: must reject firstStart immediately without hanging.
        await worker.close();
        await handledFirstStart;
        expect(
          firstStartError,
          isA<StateError>().having(
            (e) => e.message,
            'message',
            contains('closed during startup'),
          ),
        );
        expect(worker.isRunning, isFalse);

        // Subsequent start() must succeed cleanly without deadlock.
        nextSpawn = Completer<Map<String, Object?>>();
        final secondStart = worker.start(_pathsB);
        final secondSpawn = await nextSpawn.future;
        final controlPort = secondSpawn['controlPort'] as SendPort;
        controlPort.send(<String, Object?>{'action': 'ready'});

        await secondStart;
        expect(worker.isRunning, isTrue);

        final audio = await worker.synthesize(
          phonemeCodepoints: const <int>[104, 111, 109, 111],
          sid: 3,
          speed: 1.1,
        );
        expect(audio.sampleRate, 24000);
        expect(audio.samples, hasLength(4));
      },
    );

    test(
      'close() waiting on slow Epoch 1 ack never kills newly started Epoch 2 isolate',
      () async {
        final telemetry = ReceivePort();
        addTearDown(telemetry.close);

        final disposedModels = <String>[];
        Completer<Map<String, Object?>> nextSpawn =
            Completer<Map<String, Object?>>();
        Completer<void> firstDisposeSeen = Completer<void>();

        telemetry.listen((dynamic msg) {
          if (msg is! Map) return;
          if (msg['event'] == 'spawned') {
            if (!nextSpawn.isCompleted) {
              nextSpawn.complete(msg.cast<String, Object?>());
            }
          } else if (msg['event'] == 'disposed') {
            final modelPath = msg['modelPath'] as String;
            disposedModels.add(modelPath);
            if (modelPath == _pathsA.modelPath &&
                !firstDisposeSeen.isCompleted) {
              firstDisposeSeen.complete();
            }
          }
        });

        final worker = KittenTtsWorker(
          workerEntryPoint: _buildControlledWorkerEntry(
            telemetryPort: telemetry.sendPort,
          ),
        );
        addTearDown(worker.close);

        // Start Epoch 1 with held close ack.
        final start1 = worker.start(_pathsA);
        final spawn1 = await nextSpawn.future;
        final control1 = spawn1['controlPort'] as SendPort;
        control1.send(<String, Object?>{
          'action': 'ready',
          'holdCloseAck': true,
        });
        await start1;
        expect(worker.isRunning, isTrue);

        // Begin closing Epoch 1 (coalesced close() calls share the same future).
        final close1 = worker.close();
        final close1Duplicate = worker.close();
        expect(identical(close1, close1Duplicate), isTrue);
        await firstDisposeSeen.future;

        // Immediately start Epoch 2 while Epoch 1 close() is still awaiting ack.
        nextSpawn = Completer<Map<String, Object?>>();
        final start2 = worker.start(_pathsB);

        // Release Epoch 1's close ack so Epoch 1 finishes and Epoch 2 spawns.
        control1.send(<String, Object?>{'action': 'release_close_ack'});
        await close1;

        final spawn2 = await nextSpawn.future;
        expect(spawn2['modelPath'], _pathsB.modelPath);
        final control2 = spawn2['controlPort'] as SendPort;
        control2.send(<String, Object?>{'action': 'ready'});

        await start2;
        expect(worker.isRunning, isTrue);
        expect(disposedModels, <String>[_pathsA.modelPath]);

        // Epoch 2 remains alive and serves synthesis requests.
        final audio = await worker.synthesize(
          phonemeCodepoints: const <int>[97, 98, 99],
        );
        expect(audio.samples, hasLength(3));
      },
    );

    test(
      'startup cancel right as commandPort arrives sends close so native tts.free() runs before isolate kill',
      () async {
        final telemetry = ReceivePort();
        addTearDown(telemetry.close);

        final spawnCompleter = Completer<Map<String, Object?>>();
        final readySentCompleter = Completer<void>();
        final disposedCompleter = Completer<String>();

        telemetry.listen((dynamic msg) {
          if (msg is! Map) return;
          if (msg['event'] == 'spawned' && !spawnCompleter.isCompleted) {
            spawnCompleter.complete(msg.cast<String, Object?>());
          } else if (msg['event'] == 'ready_sent' &&
              !readySentCompleter.isCompleted) {
            readySentCompleter.complete();
          } else if (msg['event'] == 'disposed' &&
              !disposedCompleter.isCompleted) {
            disposedCompleter.complete(msg['modelPath'] as String);
          }
        });

        final worker = KittenTtsWorker(
          workerEntryPoint: _buildControlledWorkerEntry(
            telemetryPort: telemetry.sendPort,
          ),
        );
        addTearDown(worker.close);

        final startFuture = worker.start(_pathsA);
        final handledStart = startFuture.catchError((Object _) {});
        final spawn = await spawnCompleter.future;
        final control = spawn['controlPort'] as SendPort;

        // Trigger worker initialization so commandPort is emitted, then close
        // immediately via microtask hook while readyCompleter settles.
        control.send(<String, Object?>{'action': 'ready'});
        await readySentCompleter.future;
        final closeFuture = worker.close();
        await Future.wait(<Future<void>>[handledStart, closeFuture]);

        expect(await disposedCompleter.future, _pathsA.modelPath);
        expect(worker.isRunning, isFalse);
      },
    );

    test(
      'cancelPending() skips queued synthesis requests 2..5 in worker without running inference',
      () async {
        final tempDir = await Directory.systemTemp.createTemp(
          'kitten_worker_gate_',
        );
        addTearDown(() async {
          if (tempDir.existsSync()) {
            await tempDir.delete(recursive: true);
          }
        });
        final gatePath = p.join(tempDir.path, 'release.gate');

        final telemetry = ReceivePort();
        addTearDown(telemetry.close);

        final spawnCompleter = Completer<Map<String, Object?>>();
        final enteredFirst = Completer<void>();
        final generatedCodepoints = <List<int>>[];

        telemetry.listen((dynamic msg) {
          if (msg is! Map) return;
          if (msg['event'] == 'spawned' && !spawnCompleter.isCompleted) {
            spawnCompleter.complete(msg.cast<String, Object?>());
          } else if (msg['event'] == 'entered_first' &&
              !enteredFirst.isCompleted) {
            enteredFirst.complete();
          } else if (msg['event'] == 'generate') {
            generatedCodepoints.add(
              (msg['codepoints'] as List).cast<int>(),
            );
          }
        });

        final worker = KittenTtsWorker(
          workerEntryPoint: _buildControlledWorkerEntry(
            telemetryPort: telemetry.sendPort,
            gateFilePath: gatePath,
          ),
        );
        addTearDown(worker.close);

        final startFuture = worker.start(_pathsA);
        final spawn = await spawnCompleter.future;
        (spawn['controlPort'] as SendPort).send(<String, Object?>{
          'action': 'ready',
        });
        await startFuture;

        // Request 1 starts running on the worker isolate and pauses on gate.
        final req1 = worker.synthesize(phonemeCodepoints: const <int>[1]);
        Object? err1;
        final handled1 = req1.catchError((Object e) {
          err1 = e;
          return SynthesizedAudio(samples: Float32List(0), sampleRate: 0);
        });
        await enteredFirst.future;

        // Queue requests 2..5 while request 1 is busy on the worker thread.
        final cancelledErrors = <Object>[];
        final supersededFutures = <Future<void>>[];
        for (var i = 2; i <= 5; i++) {
          supersededFutures.add(
            worker
                .synthesize(phonemeCodepoints: <int>[i])
                .then((_) {})
                .catchError((Object e) {
                  cancelledErrors.add(e);
                }),
          );
        }

        // Cancel all pending requests (1..5), then submit request 6.
        worker.cancelPending();
        final req6 = worker.synthesize(
          phonemeCodepoints: const <int>[6, 60],
        );

        // Release request 1 on the worker thread.
        File(gatePath).writeAsBytesSync(const <int>[1]);

        await handled1;
        await Future.wait(supersededFutures);
        final audio6 = await req6;

        expect(err1, isA<StateError>());
        expect(cancelledErrors, hasLength(4));
        expect(cancelledErrors.every((e) => e is StateError), isTrue);
        expect(audio6.samples, hasLength(2));

        // Requests 2, 3, 4, and 5 must NEVER have invoked `generate`!
        expect(generatedCodepoints, <List<int>>[
          const <int>[1],
          const <int>[6, 60],
        ]);
      },
    );
  });
}
