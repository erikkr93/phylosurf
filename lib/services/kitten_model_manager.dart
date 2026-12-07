import 'dart:async';
import 'dart:io';
import 'dart:isolate';

import 'package:archive/archive.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

/// Default KittenTTS speaker ID (`3: Voice 3 (Female)`).
const int kDefaultKittenSpeakerId = 3;

/// Default KittenTTS speech rate multiplier (`1.10x`).
const double kDefaultKittenSpeechSpeed = 1.10;

enum KittenModelStage { checking, downloading, extracting, ready }

class KittenModelProgress {
  const KittenModelProgress({
    required this.stage,
    required this.message,
    this.fraction,
  });

  final KittenModelStage stage;
  final String message;
  final double? fraction;
}

class KittenModelPaths {
  const KittenModelPaths({
    required this.directory,
    required this.modelPath,
    required this.voicesPath,
    required this.tokensPath,
  });

  final String directory;
  final String modelPath;
  final String voicesPath;
  final String tokensPath;
}

class KittenModelSpec {
  const KittenModelSpec({
    required this.id,
    required this.displayName,
    required this.subtitle,
    required this.parametersLabel,
    required this.approxSizeMb,
    required this.modelFileName,
    required this.downloadUrl,
  });

  final String id;
  final String displayName;
  final String subtitle;
  final String parametersLabel;
  final double approxSizeMb;
  final String modelFileName;
  final String downloadUrl;

  Uri get downloadUri => Uri.parse(downloadUrl);
}

class KittenModelCatalog {
  const KittenModelCatalog._();

  static const KittenModelSpec nanoV02Fp16 = KittenModelSpec(
    id: 'kitten-nano-en-v0_2-fp16',
    displayName: 'KittenTTS Nano v0.2 (fp16)',
    subtitle: 'Smallest v0.2 fp16 model',
    parametersLabel: '~15M params',
    approxSizeMb: 25.4,
    modelFileName: 'model.fp16.onnx',
    downloadUrl:
        'https://github.com/k2-fsa/sherpa-onnx/releases/download/tts-models/kitten-nano-en-v0_2-fp16.tar.bz2',
  );

  static const KittenModelSpec nanoV08Int8 = KittenModelSpec(
    id: 'kitten-nano-en-v0_8-int8',
    displayName: 'KittenTTS Nano v0.8 (int8)',
    subtitle: 'v0.8 architecture, int8 quantized',
    parametersLabel: '~15M params',
    approxSizeMb: 29.8,
    modelFileName: 'model.onnx',
    downloadUrl:
        'https://github.com/k2-fsa/sherpa-onnx/releases/download/tts-models/kitten-nano-en-v0_8-int8.tar.bz2',
  );

  static const KittenModelSpec microV08 = KittenModelSpec(
    id: 'kitten-micro-en-v0_8',
    displayName: 'KittenTTS Micro v0.8 (int8)',
    subtitle: 'Balanced quality & size, int8 quantized',
    parametersLabel: '~40M params',
    approxSizeMb: 42.4,
    modelFileName: 'model.onnx',
    downloadUrl:
        'https://github.com/k2-fsa/sherpa-onnx/releases/download/tts-models/kitten-micro-en-v0_8.tar.bz2',
  );

  static const KittenModelSpec nanoV08Fp32 = KittenModelSpec(
    id: 'kitten-nano-en-v0_8-fp32',
    displayName: 'KittenTTS Nano v0.8 (fp32)',
    subtitle: 'Full fp32 precision (app default)',
    parametersLabel: '~15M params',
    approxSizeMb: 60.9,
    modelFileName: 'model.onnx',
    downloadUrl:
        'https://github.com/k2-fsa/sherpa-onnx/releases/download/tts-models/kitten-nano-en-v0_8-fp32.tar.bz2',
  );

  static const KittenModelSpec miniV08 = KittenModelSpec(
    id: 'kitten-mini-en-v0_8',
    displayName: 'KittenTTS Mini v0.8 (int8)',
    subtitle: 'Largest v0.8 model, highest v0.8 capacity',
    parametersLabel: '~80M params',
    approxSizeMb: 64.4,
    modelFileName: 'model.onnx',
    downloadUrl:
        'https://github.com/k2-fsa/sherpa-onnx/releases/download/tts-models/kitten-mini-en-v0_8.tar.bz2',
  );

  static const KittenModelSpec miniV01Fp16 = KittenModelSpec(
    id: 'kitten-mini-en-v0_1-fp16',
    displayName: 'KittenTTS Mini v0.1 (fp16)',
    subtitle: 'Full fp16 80M reference model',
    parametersLabel: '~80M params',
    approxSizeMb: 149.4,
    modelFileName: 'model.fp16.onnx',
    downloadUrl:
        'https://github.com/k2-fsa/sherpa-onnx/releases/download/tts-models/kitten-mini-en-v0_1-fp16.tar.bz2',
  );

  static const List<KittenModelSpec> all = [
    nanoV02Fp16,
    nanoV08Int8,
    microV08,
    nanoV08Fp32,
    miniV08,
    miniV01Fp16,
  ];
}

class KittenModelManager {
  static const String modelId = 'kitten-nano-en-v0_8-fp32';
  static const String modelFileName = 'model.onnx';
  static const String voicesFileName = 'voices.bin';
  static const String tokensFileName = 'tokens.txt';

  static const List<String> _obsoleteModelIds = [
    'kitten-nano-en-v0_2-fp16',
    'kitten-micro-en-v0_8',
  ];

  static final Uri defaultDownloadUri =
      KittenModelCatalog.nanoV08Fp32.downloadUri;

  KittenModelManager({
    KittenModelSpec? spec,
    http.Client? client,
    Future<Directory> Function()? baseDirProvider,
    Uri? downloadUri,
    this.cleanupObsoleteModels = true,
    this.connectTimeout = const Duration(seconds: 15),
    this.chunkTimeout = const Duration(seconds: 20),
  }) : _spec = spec ?? KittenModelCatalog.nanoV08Fp32,
       _client = client ?? http.Client(),
       _ownsClient = client == null,
       _baseDirProvider = baseDirProvider ?? getApplicationSupportDirectory,
       _downloadUri =
           downloadUri ??
           (spec ?? KittenModelCatalog.nanoV08Fp32).downloadUri;

  final KittenModelSpec _spec;
  final http.Client _client;
  final bool _ownsClient;
  final Future<Directory> Function() _baseDirProvider;
  final Uri _downloadUri;
  final bool cleanupObsoleteModels;
  final Duration connectTimeout;
  final Duration chunkTimeout;

  KittenModelSpec get spec => _spec;

  int _generation = 0;
  bool _isDisposed = false;
  StreamSubscription<List<int>>? _activeDownloadSub;
  Completer<void>? _activeDownloadCompleter;
  Completer<void>? _activeSinkClosed;
  KittenModelProgress? _lastProgress;
  Future<KittenModelPaths>? _inFlightEnsure;
  final List<void Function(KittenModelProgress progress)> _progressListeners =
      [];

  void dispose() {
    if (_isDisposed) {
      return;
    }
    _isDisposed = true;
    _generation++;
    _inFlightEnsure = null;
    _lastProgress = null;
    _progressListeners.clear();
    unawaited(_cancelActiveDownload());
    if (_ownsClient) {
      _client.close();
    }
  }

  Future<void> _cancelActiveDownload() async {
    final sub = _activeDownloadSub;
    _activeDownloadSub = null;
    final completer = _activeDownloadCompleter;
    _activeDownloadCompleter = null;
    if (completer != null && !completer.isCompleted) {
      completer.completeError(StateError('Model download cancelled'));
    }
    if (sub != null) {
      try {
        await sub.cancel();
      } catch (_) {}
    }
  }

  /// Returns the cached [KittenModelPaths] if all required model files exist
  /// and are non-empty, or `null` otherwise.
  Future<KittenModelPaths?> getReadyModelPaths() async {
    final modelsRoot = await _resolveModelsRoot();
    final targetDir = p.join(modelsRoot.path, _spec.id);
    final paths = _pathsForDirectory(targetDir);

    if (await _isNonEmptyFile(paths.modelPath) &&
        await _isNonEmptyFile(paths.voicesPath) &&
        await _isNonEmptyFile(paths.tokensPath)) {
      return paths;
    }
    return null;
  }

  /// Deletes the cached model directory for [_spec] if it exists, cancelling
  /// any in-flight download or extraction for [_spec].
  Future<void> deleteCachedModel() async {
    _generation++;
    _inFlightEnsure = null;
    _lastProgress = null;
    final sinkClosed = _activeSinkClosed;
    await _cancelActiveDownload();
    if (sinkClosed != null) {
      await sinkClosed.future;
    }

    final modelsRoot = await _resolveModelsRoot();
    final targetDir = Directory(p.join(modelsRoot.path, _spec.id));
    if (targetDir.existsSync()) {
      await targetDir.delete(recursive: true);
    }
  }

  /// Returns the total size in bytes of files inside the cached model
  /// directory for [_spec], or `null` if the directory does not exist.
  Future<int?> getCachedModelSizeBytes() async {
    final modelsRoot = await _resolveModelsRoot();
    final targetDir = Directory(p.join(modelsRoot.path, _spec.id));
    if (!targetDir.existsSync()) {
      return null;
    }
    var totalBytes = 0;
    await for (final entity in targetDir.list(
      recursive: true,
      followLinks: false,
    )) {
      if (entity is File) {
        try {
          totalBytes += await entity.length();
        } catch (_) {
          // Ignore transient stat errors.
        }
      }
    }
    return totalBytes;
  }

  /// Ensures the configured KittenTTS model files are downloaded, extracted,
  /// and ready on disk. Concurrent calls share a single in-flight operation.
  Future<KittenModelPaths> ensureModelReady({
    void Function(KittenModelProgress progress)? onProgress,
  }) async {
    if (_isDisposed) {
      throw StateError('KittenModelManager has been disposed');
    }

    final existing = _inFlightEnsure;
    if (existing != null) {
      if (onProgress != null) {
        _progressListeners.add(onProgress);
        final last = _lastProgress;
        if (last != null) {
          try {
            onProgress(last);
          } catch (_) {}
        }
      }
      try {
        return await existing;
      } finally {
        if (onProgress != null) {
          _progressListeners.remove(onProgress);
        }
      }
    }

    if (onProgress != null) {
      _progressListeners.add(onProgress);
    }
    _lastProgress = null;
    final gen = _generation;
    final future = _ensureModelReadyInternal(gen);
    _inFlightEnsure = future;
    try {
      return await future;
    } finally {
      if (identical(_inFlightEnsure, future)) {
        _inFlightEnsure = null;
        _lastProgress = null;
      }
      if (onProgress != null) {
        _progressListeners.remove(onProgress);
      }
    }
  }

  Future<KittenModelPaths> _ensureModelReadyInternal(int gen) async {
    _emitProgress(
      const KittenModelProgress(
        stage: KittenModelStage.checking,
        message: 'Checking KittenTTS voice model...',
      ),
      gen: gen,
    );

    final cached = await getReadyModelPaths();
    if (_isDisposed || gen != _generation) {
      throw StateError('Model download cancelled');
    }
    if (cached != null) {
      _emitProgress(
        const KittenModelProgress(
          stage: KittenModelStage.ready,
          message: 'Voice model ready.',
          fraction: 1.0,
        ),
        gen: gen,
      );
      return cached;
    }

    final modelsRoot = await _resolveModelsRoot();
    if (_isDisposed || gen != _generation) {
      throw StateError('Model download cancelled');
    }
    if (!modelsRoot.existsSync()) {
      await modelsRoot.create(recursive: true);
    }

    final suffix = gen == 0 ? '' : '.$gen';
    final archivePartFile = File(
      p.join(modelsRoot.path, '${_spec.id}$suffix.tar.bz2.part'),
    );
    final stagingDir = Directory(
      p.join(modelsRoot.path, '${_spec.id}$suffix.staging'),
    );
    final targetDir = Directory(p.join(modelsRoot.path, _spec.id));

    try {
      if (archivePartFile.existsSync()) {
        await archivePartFile.delete();
      }
      if (stagingDir.existsSync()) {
        await stagingDir.delete(recursive: true);
      }

      _emitProgress(
        const KittenModelProgress(
          stage: KittenModelStage.downloading,
          message: 'Downloading voice model...',
          fraction: 0.0,
        ),
        gen: gen,
      );

      final request = http.Request('GET', _downloadUri);
      final response = await _client.send(request).timeout(connectTimeout);
      if (_isDisposed || gen != _generation) {
        await response.stream
            .timeout(chunkTimeout)
            .drain<void>()
            .catchError((Object _) {});
        throw StateError('Model download cancelled');
      }
      if (response.statusCode != 200) {
        await response.stream
            .timeout(chunkTimeout)
            .drain<void>()
            .catchError((Object _) {});
        throw HttpException(
          'Failed to download KittenTTS model (HTTP ${response.statusCode})',
          uri: _downloadUri,
        );
      }

      final totalBytes = response.contentLength;
      var receivedBytes = 0;
      var unflushedBytes = 0;
      final throttleWatch = Stopwatch()..start();
      var lastEmittedBytes = -1;

      void emitDownloadProgress() {
        final mb = (receivedBytes / (1024 * 1024)).toStringAsFixed(1);
        final double? fraction = (totalBytes != null && totalBytes > 0)
            ? (receivedBytes / totalBytes).clamp(0.0, 1.0) * 0.85
            : null;
        final totalLabel = (totalBytes != null && totalBytes > 0)
            ? ' / ${(totalBytes / (1024 * 1024)).toStringAsFixed(1)} MB'
            : ' MB';

        _emitProgress(
          KittenModelProgress(
            stage: KittenModelStage.downloading,
            message: 'Downloading voice model ($mb$totalLabel)...',
            fraction: fraction,
          ),
          gen: gen,
        );
        lastEmittedBytes = receivedBytes;
        throttleWatch.reset();
      }

      final sink = archivePartFile.openWrite();
      final sinkClosed = Completer<void>();
      _activeSinkClosed = sinkClosed;
      final downloadCompleter = Completer<void>();
      _activeDownloadCompleter = downloadCompleter;
      late final StreamSubscription<List<int>> sub;
      sub = response.stream.timeout(chunkTimeout).listen(
        (chunk) {
          if (_isDisposed || gen != _generation) {
            if (!downloadCompleter.isCompleted) {
              downloadCompleter.completeError(
                StateError('Model download cancelled'),
              );
            }
            return;
          }
          sink.add(chunk);
          receivedBytes += chunk.length;
          unflushedBytes += chunk.length;
          if (unflushedBytes >= 1024 * 1024) {
            unflushedBytes = 0;
            sub.pause(sink.flush());
          }

          final isFinalChunk = totalBytes != null &&
              totalBytes > 0 &&
              receivedBytes >= totalBytes;
          if (lastEmittedBytes < 0 ||
              isFinalChunk ||
              throttleWatch.elapsedMilliseconds >= 100) {
            emitDownloadProgress();
          }
        },
        onError: (Object error, StackTrace stackTrace) {
          if (!downloadCompleter.isCompleted) {
            downloadCompleter.completeError(error, stackTrace);
          }
        },
        onDone: () {
          if (!downloadCompleter.isCompleted) {
            downloadCompleter.complete();
          }
        },
        cancelOnError: true,
      );
      _activeDownloadSub = sub;

      try {
        await downloadCompleter.future;
        if (receivedBytes > 0 && lastEmittedBytes != receivedBytes) {
          emitDownloadProgress();
        }
      } finally {
        if (identical(_activeDownloadSub, sub)) {
          _activeDownloadSub = null;
        }
        if (identical(_activeDownloadCompleter, downloadCompleter)) {
          _activeDownloadCompleter = null;
        }
        try {
          await sub.cancel();
        } catch (_) {}
        try {
          await sink.close();
        } finally {
          if (identical(_activeSinkClosed, sinkClosed)) {
            _activeSinkClosed = null;
          }
          if (!sinkClosed.isCompleted) {
            sinkClosed.complete();
          }
        }
      }

      if (_isDisposed || gen != _generation) {
        throw StateError('Model download cancelled');
      }

      if (totalBytes != null && totalBytes > 0 && receivedBytes < totalBytes) {
        throw HttpException(
          'Incomplete model download ($receivedBytes / $totalBytes bytes)',
          uri: _downloadUri,
        );
      }

      _emitProgress(
        const KittenModelProgress(
          stage: KittenModelStage.extracting,
          message: 'Extracting voice model files...',
          fraction: 0.9,
        ),
        gen: gen,
      );

      final archivePath = archivePartFile.path;
      final stagingPath = stagingDir.path;
      final targetModelFileName = _spec.modelFileName;
      await _runExtractInIsolate(
        archivePath: archivePath,
        stagingDirPath: stagingPath,
        targetModelFileName: targetModelFileName,
      );

      if (_isDisposed || gen != _generation) {
        if (stagingDir.existsSync()) {
          try {
            await stagingDir.delete(recursive: true);
          } catch (_) {}
        }
        throw StateError('Model download cancelled');
      }

      if (targetDir.existsSync()) {
        await targetDir.delete(recursive: true);
      }
      await stagingDir.rename(targetDir.path);
      if (cleanupObsoleteModels) {
        await _cleanupObsoleteModels(modelsRoot);
      }

      final readyPaths = _pathsForDirectory(targetDir.path);
      _emitProgress(
        const KittenModelProgress(
          stage: KittenModelStage.ready,
          message: 'Voice model ready.',
          fraction: 1.0,
        ),
        gen: gen,
      );
      return readyPaths;
    } finally {
      if (archivePartFile.existsSync()) {
        try {
          await archivePartFile.delete();
        } catch (_) {}
      }
      if (stagingDir.existsSync()) {
        try {
          await stagingDir.delete(recursive: true);
        } catch (_) {}
      }
    }
  }

  Future<void> _cleanupObsoleteModels(Directory modelsRoot) async {
    for (final obsoleteId in _obsoleteModelIds) {
      if (obsoleteId == _spec.id) {
        continue;
      }
      final obsoleteDir = Directory(p.join(modelsRoot.path, obsoleteId));
      if (obsoleteDir.existsSync()) {
        try {
          await obsoleteDir.delete(recursive: true);
        } catch (_) {
          // Best-effort cleanup of previous model versions.
        }
      }
    }
  }

  Future<Directory> _resolveModelsRoot() async {
    final baseDir = await _baseDirProvider();
    return Directory(p.join(baseDir.path, 'tts_models'));
  }

  KittenModelPaths _pathsForDirectory(String dirPath) {
    return KittenModelPaths(
      directory: dirPath,
      modelPath: p.join(dirPath, _spec.modelFileName),
      voicesPath: p.join(dirPath, voicesFileName),
      tokensPath: p.join(dirPath, tokensFileName),
    );
  }

  Future<bool> _isNonEmptyFile(String filePath) async {
    final file = File(filePath);
    return await file.exists() && await file.length() > 0;
  }

  void _emitProgress(KittenModelProgress progress, {int? gen}) {
    if (_isDisposed || (gen != null && gen != _generation)) {
      return;
    }
    _lastProgress = progress;
    for (final listener in List.of(_progressListeners)) {
      try {
        listener(progress);
      } catch (_) {}
    }
  }
}

Future<void> _runExtractInIsolate({
  required String archivePath,
  required String stagingDirPath,
  required String targetModelFileName,
}) {
  return Isolate.run(
    () => _extractRequiredModelFiles(
      archivePath: archivePath,
      stagingDirPath: stagingDirPath,
      targetModelFileName: targetModelFileName,
    ),
  );
}

void _extractRequiredModelFiles({
  required String archivePath,
  required String stagingDirPath,
  required String targetModelFileName,
}) {
  final stagingDir = Directory(stagingDirPath);
  if (stagingDir.existsSync()) {
    stagingDir.deleteSync(recursive: true);
  }
  stagingDir.createSync(recursive: true);

  var extractedExactModel = false;
  final bz2Input = InputFileStream(archivePath);
  final lazyTar = BZip2Decoder().decodeLazy(bz2Input, verify: true);
  try {
    TarDecoder().decodeStream(
      lazyTar,
      verify: true,
      keepEntries: false,
      callback: (entry) {
        if (!entry.isFile || entry.isSymbolicLink) {
          return;
        }

        final normalized = entry.name.replaceAll('\\', '/');
        final segments = normalized
            .split('/')
            .where((s) => s.isNotEmpty)
            .toList(growable: false);
        if (segments.isEmpty ||
            segments.contains('espeak-ng-data') ||
            segments.contains('__MACOSX') ||
            segments.any((s) => s != '.' && s.startsWith('.'))) {
          return;
        }

        final fileName = p.posix.basename(normalized);
        final String outputFileName;
        if (fileName == KittenModelManager.voicesFileName) {
          outputFileName = KittenModelManager.voicesFileName;
        } else if (fileName == KittenModelManager.tokensFileName) {
          outputFileName = KittenModelManager.tokensFileName;
        } else if (fileName == targetModelFileName) {
          outputFileName = targetModelFileName;
          extractedExactModel = true;
        } else if (fileName.endsWith('.onnx') && !extractedExactModel) {
          outputFileName = targetModelFileName;
        } else {
          return;
        }

        final outPath = p.join(stagingDirPath, outputFileName);
        final outStream = OutputFileStream(outPath);
        try {
          entry.writeContent(outStream);
        } finally {
          outStream.closeSync();
        }
      },
    );
  } finally {
    try {
      lazyTar.closeSync();
    } catch (_) {}
    bz2Input.closeSync();
  }

  final requiredFileNames = [
    targetModelFileName,
    KittenModelManager.voicesFileName,
    KittenModelManager.tokensFileName,
  ];
  final missingOrEmpty = <String>[];
  for (final fileName in requiredFileNames) {
    final extractedFile = File(p.join(stagingDirPath, fileName));
    if (!extractedFile.existsSync() || extractedFile.lengthSync() <= 0) {
      missingOrEmpty.add(fileName);
    }
  }
  if (missingOrEmpty.isNotEmpty) {
    throw StateError(
      'Extracted KittenTTS archive is missing or has empty required files: '
      '${missingOrEmpty.join(', ')}',
    );
  }
}
