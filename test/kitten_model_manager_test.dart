import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:ncbi_taxonomy_explorer/services/kitten_model_manager.dart';
import 'package:path/path.dart' as p;

Uint8List _buildTestArchive({
  required List<int> modelBytes,
  required List<int> voicesBytes,
  required String tokensContent,
  List<int>? espeakBytes,
  String archiveRootDir = KittenModelManager.modelId,
  String archiveModelFileName = KittenModelManager.modelFileName,
}) {
  final archive = Archive()
    ..add(
      ArchiveFile.bytes(
        '$archiveRootDir/$archiveModelFileName',
        modelBytes,
      ),
    )
    ..add(
      ArchiveFile.bytes(
        '$archiveRootDir/${KittenModelManager.voicesFileName}',
        voicesBytes,
      ),
    )
    ..add(
      ArchiveFile.string(
        '$archiveRootDir/${KittenModelManager.tokensFileName}',
        tokensContent,
      ),
    );

  if (espeakBytes != null) {
    archive.add(
      ArchiveFile.bytes(
        '$archiveRootDir/espeak-ng-data/en_dict',
        espeakBytes,
      ),
    );
  }

  final tarBytes = TarEncoder().encodeBytes(archive);
  return BZip2Encoder().encodeBytes(tarBytes);
}

class _FakeArchiveClient extends http.BaseClient {
  _FakeArchiveClient({
    required this.statusCode,
    required this.bodyBytes,
    this.chunkSize = 64,
    this.onSend,
  });

  final int statusCode;
  final List<int> bodyBytes;
  final int chunkSize;
  final Future<void> Function()? onSend;

  int requestCount = 0;
  final List<Uri> requestedUris = [];

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    requestCount++;
    requestedUris.add(request.url);
    if (onSend != null) {
      await onSend!();
    }

    Stream<List<int>> chunkedStream() async* {
      for (var offset = 0; offset < bodyBytes.length; offset += chunkSize) {
        final end = offset + chunkSize < bodyBytes.length
            ? offset + chunkSize
            : bodyBytes.length;
        yield bodyBytes.sublist(offset, end);
      }
    }

    return http.StreamedResponse(
      chunkedStream(),
      statusCode,
      contentLength: bodyBytes.length,
      request: request,
    );
  }
}

void main() {
  late Directory tempDir;
  final testUri = Uri.parse(
    'https://example.test/kitten-nano-en-v0_8-fp32.tar.bz2',
  );
  final modelBytes = List<int>.generate(256, (i) => i % 251);
  final voicesBytes = List<int>.generate(128, (i) => (i * 7) % 256);
  const tokensContent = 'a 1\nb 2\nc 3\n';
  final espeakBytes = List<int>.filled(64, 42);
  late Uint8List validArchiveBytes;

  setUpAll(() {
    validArchiveBytes = _buildTestArchive(
      modelBytes: modelBytes,
      voicesBytes: voicesBytes,
      tokensContent: tokensContent,
      espeakBytes: espeakBytes,
    );
  });

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('kitten_model_test_');
  });

  tearDown(() async {
    if (tempDir.existsSync()) {
      await tempDir.delete(recursive: true);
    }
  });

  test(
    'downloads and extracts required files, skips espeak-ng-data, cleans temp files, and reports progress',
    () async {
      final client = _FakeArchiveClient(
        statusCode: 200,
        bodyBytes: validArchiveBytes,
        chunkSize: 32,
      );
      final manager = KittenModelManager(
        client: client,
        baseDirProvider: () async => tempDir,
        downloadUri: testUri,
      );
      addTearDown(manager.dispose);

      expect(await manager.getReadyModelPaths(), isNull);

      final progressEvents = <KittenModelProgress>[];
      final paths = await manager.ensureModelReady(
        onProgress: progressEvents.add,
      );

      expect(client.requestCount, 1);
      expect(client.requestedUris, [testUri]);

      expect(
        paths.directory,
        p.join(tempDir.path, 'tts_models', KittenModelManager.modelId),
      );
      expect(File(paths.modelPath).readAsBytesSync(), modelBytes);
      expect(File(paths.voicesPath).readAsBytesSync(), voicesBytes);
      expect(File(paths.tokensPath).readAsStringSync(), tokensContent);

      // espeak-ng-data and all non-required entries must be skipped.
      expect(
        Directory(p.join(paths.directory, 'espeak-ng-data')).existsSync(),
        isFalse,
      );
      expect(File(p.join(paths.directory, 'en_dict')).existsSync(), isFalse);
      final extractedEntries = Directory(paths.directory)
          .listSync()
          .map((e) => p.basename(e.path))
          .toSet();
      expect(extractedEntries, {
        KittenModelManager.modelFileName,
        KittenModelManager.voicesFileName,
        KittenModelManager.tokensFileName,
      });

      // Part and staging artifacts must be cleaned up.
      final modelsRoot = Directory(p.join(tempDir.path, 'tts_models'));
      expect(
        File(
          p.join(modelsRoot.path, '${KittenModelManager.modelId}.tar.bz2.part'),
        ).existsSync(),
        isFalse,
      );
      expect(
        File(
          p.join(modelsRoot.path, '${KittenModelManager.modelId}.tar.part'),
        ).existsSync(),
        isFalse,
      );
      expect(
        Directory(
          p.join(modelsRoot.path, '${KittenModelManager.modelId}.staging'),
        ).existsSync(),
        isFalse,
      );

      // Verify progress stages and fractions.
      final stages = progressEvents.map((e) => e.stage).toList();
      expect(stages, contains(KittenModelStage.downloading));
      expect(stages, contains(KittenModelStage.extracting));
      expect(stages.last, KittenModelStage.ready);
      expect(progressEvents.last.fraction, 1.0);

      final downloadFractions = progressEvents
          .where(
            (e) => e.stage == KittenModelStage.downloading && e.fraction != null,
          )
          .map((e) => e.fraction!)
          .toList();
      expect(downloadFractions, isNotEmpty);
      expect(downloadFractions.every((f) => f >= 0.0 && f <= 0.85), isTrue);
      expect(downloadFractions.last, closeTo(0.85, 1e-6));
    },
  );

  test(
    'subsequent getReadyModelPaths and ensureModelReady use cache without HTTP calls',
    () async {
      final client = _FakeArchiveClient(
        statusCode: 200,
        bodyBytes: validArchiveBytes,
      );
      final manager = KittenModelManager(
        client: client,
        baseDirProvider: () async => tempDir,
        downloadUri: testUri,
      );
      addTearDown(manager.dispose);

      final initialPaths = await manager.ensureModelReady();
      expect(client.requestCount, 1);

      final readyPaths = await manager.getReadyModelPaths();
      expect(readyPaths, isNotNull);
      expect(readyPaths!.directory, initialPaths.directory);
      expect(readyPaths.modelPath, initialPaths.modelPath);
      expect(readyPaths.voicesPath, initialPaths.voicesPath);
      expect(readyPaths.tokensPath, initialPaths.tokensPath);
      expect(client.requestCount, 1);

      final cachedProgress = <KittenModelProgress>[];
      final cachedPaths = await manager.ensureModelReady(
        onProgress: cachedProgress.add,
      );
      expect(cachedPaths.directory, initialPaths.directory);
      expect(client.requestCount, 1);
      expect(cachedProgress.last.stage, KittenModelStage.ready);
      expect(cachedProgress.last.fraction, 1.0);
    },
  );

  test(
    'concurrent ensureModelReady calls share a single HTTP download',
    () async {
      final requestStarted = Completer<void>();
      final releaseDownload = Completer<void>();
      final client = _FakeArchiveClient(
        statusCode: 200,
        bodyBytes: validArchiveBytes,
        chunkSize: 32,
        onSend: () async {
          if (!requestStarted.isCompleted) {
            requestStarted.complete();
          }
          await releaseDownload.future;
        },
      );
      final manager = KittenModelManager(
        client: client,
        baseDirProvider: () async => tempDir,
        downloadUri: testUri,
      );
      addTearDown(manager.dispose);

      final progressA = <KittenModelProgress>[];
      final progressB = <KittenModelProgress>[];
      final progressC = <KittenModelProgress>[];

      // Start two callers synchronously, then attach a third while in flight.
      final futureA = manager.ensureModelReady(onProgress: progressA.add);
      final futureB = manager.ensureModelReady(onProgress: progressB.add);

      await requestStarted.future;
      final futureC = manager.ensureModelReady(onProgress: progressC.add);
      releaseDownload.complete();

      final results = await Future.wait([futureA, futureB, futureC]);

      expect(client.requestCount, 1);
      expect(results[0].directory, results[1].directory);
      expect(results[0].directory, results[2].directory);
      expect(results[0].modelPath, results[1].modelPath);
      expect(results[0].voicesPath, results[2].voicesPath);
      expect(results[0].tokensPath, results[2].tokensPath);

      for (final events in [progressA, progressB, progressC]) {
        final stages = events.map((e) => e.stage).toList();
        expect(stages, contains(KittenModelStage.downloading));
        expect(stages, contains(KittenModelStage.extracting));
        expect(stages.last, KittenModelStage.ready);
      }
    },
  );

  test(
    'non-200 HTTP response throws cleanly and leaves no corrupt ready directory',
    () async {
      final client = _FakeArchiveClient(
        statusCode: 404,
        bodyBytes: 'Not Found'.codeUnits,
      );
      final manager = KittenModelManager(
        client: client,
        baseDirProvider: () async => tempDir,
        downloadUri: testUri,
      );
      addTearDown(manager.dispose);

      await expectLater(
        manager.ensureModelReady(),
        throwsA(
          isA<Exception>().having(
            (e) => e.toString(),
            'message',
            contains('404'),
          ),
        ),
      );

      expect(await manager.getReadyModelPaths(), isNull);

      final modelsRoot = Directory(p.join(tempDir.path, 'tts_models'));
      expect(
        Directory(
          p.join(modelsRoot.path, KittenModelManager.modelId),
        ).existsSync(),
        isFalse,
      );
      expect(
        Directory(
          p.join(modelsRoot.path, '${KittenModelManager.modelId}.staging'),
        ).existsSync(),
        isFalse,
      );
      expect(
        File(
          p.join(modelsRoot.path, '${KittenModelManager.modelId}.tar.bz2.part'),
        ).existsSync(),
        isFalse,
      );
    },
  );

  test(
    'cleans up obsolete Nano v0.2 and Micro v0.8 directories when installing default Nano v0.8 fp32',
    () async {
      final modelsRoot = Directory(p.join(tempDir.path, 'tts_models'));
      final obsoleteNanoDir = Directory(
        p.join(modelsRoot.path, 'kitten-nano-en-v0_2-fp16'),
      );
      final obsoleteMicroDir = Directory(
        p.join(modelsRoot.path, 'kitten-micro-en-v0_8'),
      );
      await obsoleteNanoDir.create(recursive: true);
      await File(
        p.join(obsoleteNanoDir.path, 'model.fp16.onnx'),
      ).writeAsBytes([1]);
      await obsoleteMicroDir.create(recursive: true);
      await File(
        p.join(obsoleteMicroDir.path, 'model.onnx'),
      ).writeAsBytes([2]);

      final client = _FakeArchiveClient(
        statusCode: 200,
        bodyBytes: validArchiveBytes,
      );
      final manager = KittenModelManager(
        client: client,
        baseDirProvider: () async => tempDir,
        downloadUri: testUri,
      );
      addTearDown(manager.dispose);

      expect(manager.spec, KittenModelCatalog.nanoV08Fp32);
      expect(KittenModelManager.modelId, 'kitten-nano-en-v0_8-fp32');

      final paths = await manager.ensureModelReady();
      expect(File(paths.modelPath).existsSync(), isTrue);
      expect(obsoleteNanoDir.existsSync(), isFalse);
      expect(obsoleteMicroDir.existsSync(), isFalse);
    },
  );

  test(
    'custom KittenModelSpec extracts model.int8.onnx to spec.modelFileName, preserves sibling models when cleanupObsoleteModels is false, and deleteCachedModel removes only that model',
    () async {
      const spec = KittenModelCatalog.nanoV08Int8;
      final modelsRoot = Directory(p.join(tempDir.path, 'tts_models'));
      final obsoleteSiblingDir = Directory(
        p.join(modelsRoot.path, KittenModelCatalog.nanoV02Fp16.id),
      );
      final microSiblingDir = Directory(
        p.join(modelsRoot.path, KittenModelCatalog.microV08.id),
      );
      await obsoleteSiblingDir.create(recursive: true);
      await File(
        p.join(
          obsoleteSiblingDir.path,
          KittenModelCatalog.nanoV02Fp16.modelFileName,
        ),
      ).writeAsBytes([1, 2, 3]);
      await microSiblingDir.create(recursive: true);
      await File(
        p.join(microSiblingDir.path, KittenModelCatalog.microV08.modelFileName),
      ).writeAsBytes([4, 5, 6]);

      final customArchiveBytes = _buildTestArchive(
        modelBytes: modelBytes,
        voicesBytes: voicesBytes,
        tokensContent: tokensContent,
        espeakBytes: espeakBytes,
        archiveRootDir: spec.id,
        archiveModelFileName: 'model.int8.onnx',
      );

      final client = _FakeArchiveClient(
        statusCode: 200,
        bodyBytes: customArchiveBytes,
      );
      final manager = KittenModelManager(
        spec: spec,
        client: client,
        baseDirProvider: () async => tempDir,
        cleanupObsoleteModels: false,
      );
      addTearDown(manager.dispose);

      expect(manager.spec, spec);

      final paths = await manager.ensureModelReady();
      expect(client.requestedUris, [spec.downloadUri]);
      expect(paths.directory, p.join(modelsRoot.path, spec.id));
      expect(paths.modelPath, p.join(paths.directory, spec.modelFileName));
      expect(File(paths.modelPath).readAsBytesSync(), modelBytes);
      expect(File(paths.voicesPath).readAsBytesSync(), voicesBytes);
      expect(File(paths.tokensPath).readAsStringSync(), tokensContent);
      expect(
        File(p.join(paths.directory, 'model.int8.onnx')).existsSync(),
        isFalse,
      );

      // Sibling models (including obsolete Nano v0.2) must remain untouched.
      expect(obsoleteSiblingDir.existsSync(), isTrue);
      expect(microSiblingDir.existsSync(), isTrue);

      // deleteCachedModel removes only this spec's cached directory.
      await manager.deleteCachedModel();
      expect(Directory(paths.directory).existsSync(), isFalse);
      expect(await manager.getReadyModelPaths(), isNull);
      expect(obsoleteSiblingDir.existsSync(), isTrue);
      expect(microSiblingDir.existsSync(), isTrue);

      // Calling deleteCachedModel when already absent is a no-op.
      await manager.deleteCachedModel();
    },
  );

  test(
    'never deletes own spec directory during obsolete cleanup when installing Nano v0.2',
    () async {
      const spec = KittenModelCatalog.nanoV02Fp16;
      final nanoArchiveBytes = _buildTestArchive(
        modelBytes: modelBytes,
        voicesBytes: voicesBytes,
        tokensContent: tokensContent,
        archiveRootDir: spec.id,
        archiveModelFileName: spec.modelFileName,
      );
      final client = _FakeArchiveClient(
        statusCode: 200,
        bodyBytes: nanoArchiveBytes,
      );
      final manager = KittenModelManager(
        spec: spec,
        client: client,
        baseDirProvider: () async => tempDir,
      );
      addTearDown(manager.dispose);

      final paths = await manager.ensureModelReady();
      expect(Directory(paths.directory).existsSync(), isTrue);
      expect(File(paths.modelPath).readAsBytesSync(), modelBytes);
      expect(await manager.getReadyModelPaths(), isNotNull);
    },
  );

  test(
    'connectTimeout and chunkTimeout abort stalled HTTP downloads cleanly',
    () async {
      final neverConnectClient = _ControlledStreamClient(
        onSend: (_) => Completer<http.StreamedResponse>().future,
      );
      final connectManager = KittenModelManager(
        client: neverConnectClient,
        baseDirProvider: () async => tempDir,
        downloadUri: testUri,
        connectTimeout: const Duration(milliseconds: 25),
        chunkTimeout: const Duration(milliseconds: 25),
      );
      addTearDown(connectManager.dispose);

      await expectLater(
        connectManager.ensureModelReady(),
        throwsA(isA<TimeoutException>()),
      );

      final streamController = StreamController<List<int>>();
      addTearDown(streamController.close);
      final stalledChunkClient = _ControlledStreamClient(
        onSend: (request) async {
          streamController.add(validArchiveBytes.sublist(0, 32));
          return http.StreamedResponse(
            streamController.stream,
            200,
            contentLength: validArchiveBytes.length,
            request: request,
          );
        },
      );
      final chunkManager = KittenModelManager(
        client: stalledChunkClient,
        baseDirProvider: () async => tempDir,
        downloadUri: testUri,
        connectTimeout: const Duration(seconds: 2),
        chunkTimeout: const Duration(milliseconds: 30),
      );
      addTearDown(chunkManager.dispose);

      await expectLater(
        chunkManager.ensureModelReady(),
        throwsA(isA<TimeoutException>()),
      );
      expect(await chunkManager.getReadyModelPaths(), isNull);
    },
  );

  test(
    'truncated HTTP stream (receivedBytes < contentLength) throws HttpException',
    () async {
      final truncatedClient = _ControlledStreamClient(
        onSend: (request) async {
          final partial = validArchiveBytes.sublist(
            0,
            validArchiveBytes.length ~/ 2,
          );
          return http.StreamedResponse(
            Stream<List<int>>.value(partial),
            200,
            contentLength: validArchiveBytes.length,
            request: request,
          );
        },
      );
      final manager = KittenModelManager(
        client: truncatedClient,
        baseDirProvider: () async => tempDir,
        downloadUri: testUri,
      );
      addTearDown(manager.dispose);

      await expectLater(
        manager.ensureModelReady(),
        throwsA(
          isA<HttpException>().having(
            (e) => e.message,
            'message',
            contains('Incomplete model download'),
          ),
        ),
      );
      expect(await manager.getReadyModelPaths(), isNull);
    },
  );

  test(
    'deleteCachedModel mid-download cancels in-flight download, leaves no targetDir, and allows fresh retry',
    () async {
      final firstChunkDelivered = Completer<void>();
      final streamController = StreamController<List<int>>();
      addTearDown(streamController.close);

      var attempt = 0;
      final client = _ControlledStreamClient(
        onSend: (request) async {
          attempt++;
          if (attempt == 1) {
            return http.StreamedResponse(
              streamController.stream,
              200,
              contentLength: validArchiveBytes.length,
              request: request,
            );
          }
          return http.StreamedResponse(
            Stream<List<int>>.value(validArchiveBytes),
            200,
            contentLength: validArchiveBytes.length,
            request: request,
          );
        },
      );

      final manager = KittenModelManager(
        client: client,
        baseDirProvider: () async => tempDir,
        downloadUri: testUri,
      );
      addTearDown(manager.dispose);

      final inFlight = manager.ensureModelReady(
        onProgress: (p) {
          if (p.stage == KittenModelStage.downloading &&
              p.fraction != null &&
              p.fraction! > 0 &&
              !firstChunkDelivered.isCompleted) {
            firstChunkDelivered.complete();
          }
        },
      );
      Object? cancelledError;
      final handledInFlight = inFlight.catchError((Object e) {
        cancelledError = e;
        return const KittenModelPaths(
          directory: '',
          modelPath: '',
          voicesPath: '',
          tokensPath: '',
        );
      });

      // Emit first chunk so download is actively writing to disk.
      await Future<void>.delayed(Duration.zero);
      streamController.add(validArchiveBytes.sublist(0, 64));
      await firstChunkDelivered.future;

      await manager.deleteCachedModel();
      await handledInFlight;

      expect(
        cancelledError,
        isA<StateError>().having(
          (e) => e.message,
          'message',
          contains('cancelled'),
        ),
      );
      expect(await manager.getReadyModelPaths(), isNull);
      expect(
        Directory(
          p.join(tempDir.path, 'tts_models', KittenModelManager.modelId),
        ).existsSync(),
        isFalse,
      );

      // Subsequent ensureModelReady starts fresh (attempt == 2) and succeeds.
      final retryPaths = await manager.ensureModelReady();
      expect(attempt, 2);
      expect(File(retryPaths.modelPath).readAsBytesSync(), modelBytes);
    },
  );

  test(
    'replays _lastProgress to late-attaching listener and isolates listener exceptions',
    () async {
      final sendGate = Completer<void>();
      final client = _FakeArchiveClient(
        statusCode: 200,
        bodyBytes: validArchiveBytes,
        onSend: () => sendGate.future,
      );
      final manager = KittenModelManager(
        client: client,
        baseDirProvider: () async => tempDir,
        downloadUri: testUri,
      );
      addTearDown(manager.dispose);

      final future1 = manager.ensureModelReady(
        onProgress: (_) {
          throw StateError('Listener error must be caught');
        },
      );
      await Future<void>.delayed(Duration.zero);

      final replayed = <KittenModelProgress>[];
      final future2 = manager.ensureModelReady(onProgress: replayed.add);
      // Late listener immediately receives replayed progress before sendGate completes.
      expect(replayed, isNotEmpty);

      sendGate.complete();
      final results = await Future.wait([future1, future2]);
      expect(results[0].modelPath, results[1].modelPath);
      expect(replayed.last.stage, KittenModelStage.ready);
    },
  );

  test(
    'skips macOS AppleDouble ._*.onnx and __MACOSX tar entries and rejects corrupt bzip2 cleanly',
    () async {
      const spec = KittenModelCatalog.nanoV08Int8;
      final archive = Archive()
        ..add(
          ArchiveFile.bytes(
            '${spec.id}/model.int8.onnx',
            modelBytes,
          ),
        )
        ..add(
          ArchiveFile.bytes(
            '${spec.id}/${KittenModelManager.voicesFileName}',
            voicesBytes,
          ),
        )
        ..add(
          ArchiveFile.string(
            '${spec.id}/${KittenModelManager.tokensFileName}',
            tokensContent,
          ),
        )
        // Trailing AppleDouble and __MACOSX junk entries that previously overwrote model.onnx!
        ..add(
          ArchiveFile.bytes(
            '__MACOSX/${spec.id}/._model.int8.onnx',
            const <int>[0, 5, 22, 7],
          ),
        )
        ..add(
          ArchiveFile.bytes(
            '${spec.id}/._model.int8.onnx',
            const <int>[0, 5, 22, 7, 99],
          ),
        )
        ..add(
          ArchiveFile.bytes(
            '${spec.id}/.DS_Store',
            const <int>[1, 2, 3, 4],
          ),
        );

      final appleDoubleBz2 = BZip2Encoder().encodeBytes(
        TarEncoder().encodeBytes(archive),
      );
      final okClient = _FakeArchiveClient(
        statusCode: 200,
        bodyBytes: appleDoubleBz2,
      );
      final okManager = KittenModelManager(
        spec: spec,
        client: okClient,
        baseDirProvider: () async => tempDir,
        cleanupObsoleteModels: false,
      );
      addTearDown(okManager.dispose);

      final paths = await okManager.ensureModelReady();
      expect(File(paths.modelPath).readAsBytesSync(), modelBytes);
      expect(
        File(p.join(paths.directory, '.DS_Store')).existsSync(),
        isFalse,
      );

      // Corrupt bzip2 stream must throw and close all file handles cleanly.
      final corruptBytes = Uint8List.fromList(<int>[
        0x42, 0x5A, 0x68, 0x39, 0xFF, 0x00, 0x12, 0x34, 0x56, 0x78,
      ]);
      final corruptClient = _FakeArchiveClient(
        statusCode: 200,
        bodyBytes: corruptBytes,
      );
      final corruptManager = KittenModelManager(
        spec: KittenModelCatalog.miniV08,
        client: corruptClient,
        baseDirProvider: () async => tempDir,
        cleanupObsoleteModels: false,
      );
      addTearDown(corruptManager.dispose);

      await expectLater(
        corruptManager.ensureModelReady(),
        throwsA(isA<Object>()),
      );
      expect(await corruptManager.getReadyModelPaths(), isNull);
    },
  );
}

class _ControlledStreamClient extends http.BaseClient {
  _ControlledStreamClient({required this.onSend});

  final Future<http.StreamedResponse> Function(http.BaseRequest request) onSend;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) =>
      onSend(request);
}
