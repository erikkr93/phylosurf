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

  KittenModelSpec get spec => _spec;

  Future<KittenModelPaths>? _inFlightEnsure;
  final List<void Function(KittenModelProgress progress)> _progressListeners =
      [];

  void dispose() {
    if (_ownsClient) {
      _client.close();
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

  /// Deletes the cached model directory for [_spec] if it exists.
  Future<void> deleteCachedModel() async {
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
    if (onProgress != null) {
      _progressListeners.add(onProgress);
    }

    final existing = _inFlightEnsure;
    if (existing != null) {
      try {
        return await existing;
      } finally {
        if (onProgress != null) {
          _progressListeners.remove(onProgress);
        }
      }
    }

    final future = _ensureModelReadyInternal();
    _inFlightEnsure = future;
    try {
      return await future;
    } finally {
      if (identical(_inFlightEnsure, future)) {
        _inFlightEnsure = null;
      }
      if (onProgress != null) {
        _progressListeners.remove(onProgress);
      }
    }
  }

  Future<KittenModelPaths> _ensureModelReadyInternal() async {
    _emitProgress(
      const KittenModelProgress(
        stage: KittenModelStage.checking,
        message: 'Checking KittenTTS voice model...',
      ),
    );

    final cached = await getReadyModelPaths();
    if (cached != null) {
      _emitProgress(
        const KittenModelProgress(
          stage: KittenModelStage.ready,
          message: 'Voice model ready.',
          fraction: 1.0,
        ),
      );
      return cached;
    }

    final modelsRoot = await _resolveModelsRoot();
    if (!modelsRoot.existsSync()) {
      await modelsRoot.create(recursive: true);
    }

    final archivePartFile = File(
      p.join(modelsRoot.path, '${_spec.id}.tar.bz2.part'),
    );
    final tempTarFile = File(p.join(modelsRoot.path, '${_spec.id}.tar.part'));
    final stagingDir = Directory(p.join(modelsRoot.path, '${_spec.id}.staging'));
    final targetDir = Directory(p.join(modelsRoot.path, _spec.id));

    try {
      if (archivePartFile.existsSync()) {
        await archivePartFile.delete();
      }
      if (tempTarFile.existsSync()) {
        await tempTarFile.delete();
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
      );

      final request = http.Request('GET', _downloadUri);
      final response = await _client.send(request);
      if (response.statusCode != 200) {
        await response.stream.listen((_) {}).cancel();
        throw HttpException(
          'Failed to download KittenTTS model (HTTP ${response.statusCode})',
          uri: _downloadUri,
        );
      }

      final totalBytes = response.contentLength;
      var receivedBytes = 0;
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
        );
        lastEmittedBytes = receivedBytes;
        throttleWatch.reset();
      }

      final sink = archivePartFile.openWrite();
      try {
        await for (final chunk in response.stream) {
          sink.add(chunk);
          receivedBytes += chunk.length;

          final isFinalChunk = totalBytes != null &&
              totalBytes > 0 &&
              receivedBytes >= totalBytes;
          if (isFinalChunk || throttleWatch.elapsedMilliseconds >= 100) {
            emitDownloadProgress();
          }
        }
        if (receivedBytes > 0 && lastEmittedBytes != receivedBytes) {
          emitDownloadProgress();
        }
      } finally {
        await sink.close();
      }

      _emitProgress(
        const KittenModelProgress(
          stage: KittenModelStage.extracting,
          message: 'Extracting voice model files...',
          fraction: 0.9,
        ),
      );

      final archivePath = archivePartFile.path;
      final stagingPath = stagingDir.path;
      final tempTarPath = tempTarFile.path;
      final targetModelFileName = _spec.modelFileName;
      await _runExtractInIsolate(
        archivePath: archivePath,
        stagingDirPath: stagingPath,
        tempTarPath: tempTarPath,
        targetModelFileName: targetModelFileName,
      );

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
      );
      return readyPaths;
    } finally {
      if (archivePartFile.existsSync()) {
        try {
          await archivePartFile.delete();
        } catch (_) {}
      }
      if (tempTarFile.existsSync()) {
        try {
          await tempTarFile.delete();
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

  void _emitProgress(KittenModelProgress progress) {
    for (final listener in List.of(_progressListeners)) {
      listener(progress);
    }
  }
}

Future<void> _runExtractInIsolate({
  required String archivePath,
  required String stagingDirPath,
  required String tempTarPath,
  required String targetModelFileName,
}) {
  return Isolate.run(
    () => _extractRequiredModelFiles(
      archivePath: archivePath,
      stagingDirPath: stagingDirPath,
      tempTarPath: tempTarPath,
      targetModelFileName: targetModelFileName,
    ),
  );
}

void _extractRequiredModelFiles({
  required String archivePath,
  required String stagingDirPath,
  required String tempTarPath,
  required String targetModelFileName,
}) {
  final stagingDir = Directory(stagingDirPath);
  if (stagingDir.existsSync()) {
    stagingDir.deleteSync(recursive: true);
  }
  stagingDir.createSync(recursive: true);

  final tempTarFile = File(tempTarPath);
  try {
    if (tempTarFile.existsSync()) {
      tempTarFile.deleteSync();
    }

    final bz2Input = InputFileStream(archivePath);
    final tarOutput = OutputFileStream(tempTarPath);
    try {
      BZip2Decoder().decodeStream(bz2Input, tarOutput, verify: true);
    } finally {
      tarOutput.closeSync();
      bz2Input.closeSync();
    }

    var extractedExactModel = false;
    final tarInput = InputFileStream(tempTarPath);
    try {
      TarDecoder().decodeStream(
        tarInput,
        verify: true,
        keepEntries: false,
        callback: (entry) {
          if (!entry.isFile || entry.isSymbolicLink) {
            return;
          }

          final normalized = entry.name.replaceAll('\\', '/');
          final segments = normalized.split('/');
          if (segments.contains('espeak-ng-data')) {
            return;
          }

          final fileName = p.basename(normalized);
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
      tarInput.closeSync();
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
  } finally {
    if (tempTarFile.existsSync()) {
      try {
        tempTarFile.deleteSync();
      } catch (_) {}
    }
  }
}
