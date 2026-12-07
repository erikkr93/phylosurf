import 'dart:async';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

import 'models.dart';
import 'taxonomy_database.dart';

const String defaultNcbiTaxdumpUrl =
    'https://ftp.ncbi.nlm.nih.gov/pub/taxonomy/new_taxdump/new_taxdump.tar.gz';

const int _ioFlushThresholdBytes = 1024 * 1024;

class UpdateCheckResult {
  const UpdateCheckResult({
    required this.updateAvailable,
    this.etag,
    this.lastModified,
    this.contentLength,
  });

  final bool updateAvailable;
  final String? etag;
  final String? lastModified;
  final int? contentLength;
}

class NcbiSyncService {
  NcbiSyncService({
    this.taxdumpUrl = defaultNcbiTaxdumpUrl,
    http.Client? httpClient,
    this.connectTimeout = const Duration(seconds: 20),
    this.chunkTimeout = const Duration(seconds: 30),
    this._isolateEntryPoint,
  }) : _client = httpClient ?? http.Client();

  final String taxdumpUrl;
  final http.Client _client;
  final Duration connectTimeout;
  final Duration chunkTimeout;
  final void Function(IsolateBuildArgs args)? _isolateEntryPoint;

  void dispose() => _client.close();

  Future<UpdateCheckResult> checkForUpdate(DatabaseStatus current) async {
    final uri = Uri.parse(taxdumpUrl);
    final res = await _client.head(uri).timeout(connectTimeout);
    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw HttpException(
        'HTTP ${res.statusCode} checking NCBI taxonomy update',
        uri: uri,
      );
    }

    final remoteEtag = _headerValue(res.headers, 'etag');
    final remoteLastMod = _headerValue(res.headers, 'last-modified');
    final contentLength = int.tryParse(
      _headerValue(res.headers, 'content-length') ?? '',
    );

    var updateAvailable = !current.exists || current.nodeCount == 0;
    if (!updateAvailable) {
      if (remoteEtag != null && current.etag != null) {
        updateAvailable = remoteEtag != current.etag;
      } else if (remoteLastMod != null && current.lastModified != null) {
        updateAvailable = remoteLastMod != current.lastModified;
      } else {
        updateAvailable = true;
      }
    }

    return UpdateCheckResult(
      updateAvailable: updateAvailable,
      etag: remoteEtag,
      lastModified: remoteLastMod,
      contentLength: contentLength,
    );
  }

  /// Downloads `new_taxdump.tar.gz`, extracts `nodes.dmp` and `names.dmp`
  /// in a background isolate, builds `taxonomy.db.staging`, and atomically
  /// swaps it into [dbPath].
  Future<({int nodeCount, int nameCount})> downloadAndBuildDatabase({
    required String dbPath,
    required void Function(IngestProgress progress) onProgress,
    Future<void> Function()? onBeforeSwap,
    bool compactImport = false,
    String? etag,
    String? lastModified,
  }) async {
    final dbDir = Directory(p.dirname(dbPath));
    if (!dbDir.existsSync()) {
      dbDir.createSync(recursive: true);
    }

    final workDir = await Directory.systemTemp.createTemp('ncbi_taxdump_');
    final tarGzFile = File(p.join(workDir.path, 'new_taxdump.tar.gz'));
    final stagingDbPath = '$dbPath.staging';

    try {
      onProgress(
        const IngestProgress(
          stage: IngestStage.downloading,
          message: 'Connecting to NCBI...',
          fraction: 0,
        ),
      );

      final uri = Uri.parse(taxdumpUrl);
      final request = http.Request('GET', uri);
      final response = await _client.send(request).timeout(connectTimeout);
      if (response.statusCode < 200 || response.statusCode >= 300) {
        await response.stream
            .timeout(chunkTimeout)
            .drain<void>()
            .catchError((_) {});
        throw HttpException(
          'Failed to download taxdump (HTTP ${response.statusCode})',
          uri: uri,
        );
      }

      final totalBytes =
          response.contentLength ??
          int.tryParse(_headerValue(response.headers, 'content-length') ?? '');
      var receivedBytes = 0;
      var unflushedBytes = 0;
      final throttleWatch = Stopwatch()..start();
      var emittedFirstChunk = false;
      var lastEmittedBytes = -1;

      void emitDownloadProgress() {
        final mb = (receivedBytes / (1024 * 1024)).toStringAsFixed(1);
        final rawFraction = totalBytes != null && totalBytes > 0
            ? (receivedBytes / totalBytes).clamp(0.0, 1.0)
            : null;
        final fraction = rawFraction != null ? rawFraction * 0.35 : null;
        final totalMb = totalBytes != null && totalBytes > 0
            ? ' / ${(totalBytes / (1024 * 1024)).toStringAsFixed(1)} MB'
            : ' MB';
        onProgress(
          IngestProgress(
            stage: IngestStage.downloading,
            message: 'Downloading new_taxdump.tar.gz ($mb$totalMb)...',
            fraction: fraction,
          ),
        );
        lastEmittedBytes = receivedBytes;
        throttleWatch.reset();
      }

      final sink = tarGzFile.openWrite();
      try {
        await for (final chunk in response.stream.timeout(chunkTimeout)) {
          sink.add(chunk);
          receivedBytes += chunk.length;
          unflushedBytes += chunk.length;
          if (unflushedBytes >= _ioFlushThresholdBytes) {
            await sink.flush();
            unflushedBytes = 0;
          }
          final isFinalChunk =
              totalBytes != null &&
              totalBytes > 0 &&
              receivedBytes >= totalBytes;
          if (!emittedFirstChunk ||
              isFinalChunk ||
              throttleWatch.elapsedMilliseconds >= 100) {
            emittedFirstChunk = true;
            emitDownloadProgress();
          }
        }
        if (receivedBytes > 0 && lastEmittedBytes != receivedBytes) {
          emitDownloadProgress();
        }
        if (unflushedBytes > 0) {
          await sink.flush();
          unflushedBytes = 0;
        }
      } finally {
        await sink.close();
      }

      if (totalBytes != null && totalBytes > 0 && receivedBytes < totalBytes) {
        throw HttpException(
          'Incomplete taxdump download ($receivedBytes / $totalBytes bytes)',
          uri: uri,
        );
      }

      final resolvedEtag = _headerValue(response.headers, 'etag') ?? etag;
      final resolvedLastModified =
          _headerValue(response.headers, 'last-modified') ?? lastModified;
      final metadata = <String, String>{
        'etag': ?resolvedEtag,
        'last_modified': ?resolvedLastModified,
      };

      final result = await runBuildInIsolate(
        tarGzPath: tarGzFile.path,
        workDirPath: workDir.path,
        stagingDbPath: stagingDbPath,
        compactImport: compactImport,
        metadata: metadata,
        onProgress: onProgress,
        isolateEntryPoint: _isolateEntryPoint,
      );

      await onBeforeSwap?.call();

      await _deleteSidecarFiles(dbPath);

      final targetFile = File(dbPath);
      final stagingFile = File(stagingDbPath);
      final backupPath = '$dbPath.bak';
      if (targetFile.existsSync()) {
        await targetFile.rename(backupPath);
      }

      try {
        await stagingFile.rename(dbPath);
      } catch (_) {
        final backupFile = File(backupPath);
        if (backupFile.existsSync() && !File(dbPath).existsSync()) {
          try {
            await backupFile.rename(dbPath);
          } catch (_) {}
        }
        rethrow;
      }

      try {
        await _deleteFileIfExists(backupPath);
      } catch (_) {}

      onProgress(
        IngestProgress(
          stage: IngestStage.done,
          message:
              'Database ready (${result.nodeCount} taxa, ${result.nameCount} names).',
          fraction: 1.0,
        ),
      );

      return result;
    } finally {
      for (final suffix in const ['', '-wal', '-shm', '-journal']) {
        final f = File('$stagingDbPath$suffix');
        try {
          if (await f.exists()) {
            await f.delete();
          }
        } catch (_) {}
      }
      try {
        if (await workDir.exists()) {
          await workDir.delete(recursive: true);
        }
      } catch (_) {}
    }
  }
}

String? _headerValue(Map<String, String> headers, String lowerCaseName) {
  final direct = headers[lowerCaseName];
  if (direct != null) return direct;
  for (final entry in headers.entries) {
    if (entry.key.toLowerCase() == lowerCaseName) {
      return entry.value;
    }
  }
  return null;
}

Future<void> _deleteFileIfExists(String path) async {
  final file = File(path);
  try {
    if (await file.exists()) {
      await file.delete();
    }
  } on FileSystemException {
    if (await file.exists()) rethrow;
  }
}

Future<void> _deleteSidecarFiles(String dbPath) async {
  for (final suffix in const ['-wal', '-shm', '-journal', '.bak']) {
    await _deleteFileIfExists('$dbPath$suffix');
  }
}

@visibleForTesting
class IsolateBuildArgs {
  const IsolateBuildArgs({
    required this.sendPort,
    required this.tarGzPath,
    required this.workDirPath,
    required this.stagingDbPath,
    required this.compactImport,
    required this.metadata,
  });

  final SendPort sendPort;
  final String tarGzPath;
  final String workDirPath;
  final String stagingDbPath;
  final bool compactImport;
  final Map<String, String> metadata;
}

@visibleForTesting
Future<({int nodeCount, int nameCount})> runBuildInIsolate({
  required String tarGzPath,
  required String workDirPath,
  required String stagingDbPath,
  required bool compactImport,
  required Map<String, String> metadata,
  required void Function(IngestProgress progress) onProgress,
  void Function(IsolateBuildArgs args)? isolateEntryPoint,
}) async {
  final receivePort = ReceivePort();
  final errorPort = ReceivePort();
  final exitPort = ReceivePort();
  final completer = Completer<({int nodeCount, int nameCount})>();
  final exitCompleter = Completer<void>();

  receivePort.listen((message) {
    if (message is IngestProgress) {
      onProgress(message);
    } else if (message is Map && message['type'] == 'done') {
      if (!completer.isCompleted) {
        completer.complete((
          nodeCount: message['nodeCount'] as int,
          nameCount: message['nameCount'] as int,
        ));
      }
    } else if (message is Map && message['type'] == 'error') {
      if (!completer.isCompleted) {
        completer.completeError(
          StateError(message['error'] as String),
        );
      }
    }
  });

  errorPort.listen((dynamic errorData) {
    final description = errorData is List && errorData.isNotEmpty
        ? '${errorData.first}'
        : '$errorData';
    if (!completer.isCompleted) {
      completer.completeError(
        StateError('Database build isolate crashed: $description'),
      );
    }
  });

  exitPort.listen((_) {
    if (!exitCompleter.isCompleted) {
      exitCompleter.complete();
    }
    Timer.run(() {
      if (!completer.isCompleted) {
        completer.completeError(
          StateError('Database build isolate exited before completing.'),
        );
      }
    });
  });

  try {
    final isolate = await Isolate.spawn<IsolateBuildArgs>(
      isolateEntryPoint ?? _buildDatabaseIsolateMain,
      IsolateBuildArgs(
        sendPort: receivePort.sendPort,
        tarGzPath: tarGzPath,
        workDirPath: workDirPath,
        stagingDbPath: stagingDbPath,
        compactImport: compactImport,
        metadata: metadata,
      ),
      onError: errorPort.sendPort,
      onExit: exitPort.sendPort,
    );

    try {
      final result = await completer.future;
      await exitCompleter.future;
      return result;
    } catch (_) {
      isolate.kill(priority: Isolate.immediate);
      await exitCompleter.future;
      rethrow;
    }
  } finally {
    receivePort.close();
    errorPort.close();
    exitPort.close();
  }
}

Future<void> _buildDatabaseIsolateMain(IsolateBuildArgs args) async {
  try {
    args.sendPort.send(
      const IngestProgress(
        stage: IngestStage.extracting,
        message: 'Extracting nodes.dmp & names.dmp...',
        fraction: 0.38,
      ),
    );

    final extracted = await extractDmpFilesFromTarGz(
      tarGzFile: File(args.tarGzPath),
      outputDir: Directory(args.workDirPath),
      targetNames: const {'nodes.dmp', 'names.dmp'},
    );

    final nodesFile = extracted['nodes.dmp'];
    final namesFile = extracted['names.dmp'];
    if (nodesFile == null || namesFile == null) {
      throw StateError('Archive did not contain nodes.dmp and names.dmp');
    }

    for (final suffix in const ['', '-wal', '-shm', '-journal']) {
      final existing = File('${args.stagingDbPath}$suffix');
      if (await existing.exists()) {
        await existing.delete();
      }
    }

    final db = sqlite3.open(args.stagingDbPath);
    var closed = false;
    try {
      final counts = await TaxonomyRepository.populateFromFiles(
        db: db,
        nodesFile: nodesFile,
        namesFile: namesFile,
        compactImport: args.compactImport,
        metadata: args.metadata,
        onProgress: (progress) {
          args.sendPort.send(
            IngestProgress(
              stage: progress.stage,
              message: progress.message,
              fraction:
                  progress.fraction ?? _defaultStageFraction(progress.stage),
            ),
          );
        },
      );
      db.close();
      closed = true;
      args.sendPort.send({
        'type': 'done',
        'nodeCount': counts.nodeCount,
        'nameCount': counts.nameCount,
      });
    } finally {
      if (!closed) {
        db.close();
      }
    }
  } catch (e) {
    args.sendPort.send({
      'type': 'error',
      'error': '$e',
    });
  }
}

double? _defaultStageFraction(IngestStage stage) {
  return switch (stage) {
    IngestStage.checking => null,
    IngestStage.downloading => 0.0,
    IngestStage.extracting => 0.38,
    IngestStage.parsingNodes => 0.50,
    IngestStage.parsingNames => 0.68,
    IngestStage.indexing => 0.84,
    IngestStage.finalizing => 0.94,
    IngestStage.done => 1.0,
  };
}

/// Streams a `.tar.gz` archive and writes only files whose basename is in
/// [targetNames] into [outputDir], using constant memory.
Future<Map<String, File>> extractDmpFilesFromTarGz({
  required File tarGzFile,
  required Directory outputDir,
  required Set<String> targetNames,
}) async {
  if (targetNames.isEmpty) {
    return <String, File>{};
  }
  if (!outputDir.existsSync()) {
    outputDir.createSync(recursive: true);
  }

  final found = <String, File>{};
  final headerBuf = BytesBuilder(copy: false);

  String? currentEntryName;
  String? currentTargetName;
  File? currentOutFile;
  int remainingBytes = 0;
  int paddingBytes = 0;
  int unflushedBytes = 0;
  IOSink? currentSink;

  Future<void> closeCurrentSink() async {
    final sink = currentSink;
    currentSink = null;
    unflushedBytes = 0;
    if (sink != null) {
      try {
        await sink.flush();
      } finally {
        await sink.close();
      }
    }
  }

  final stream = tarGzFile.openRead().transform(gzip.decoder);
  try {
    await for (final rawChunk in stream) {
      final chunk = rawChunk is Uint8List
          ? rawChunk
          : Uint8List.fromList(rawChunk);
      var offset = 0;

      while (offset < chunk.length) {
        if (remainingBytes > 0) {
          final toTake = remainingBytes < (chunk.length - offset)
              ? remainingBytes
              : (chunk.length - offset);
          final activeSink = currentSink;
          if (activeSink != null) {
            activeSink.add(
              Uint8List.sublistView(chunk, offset, offset + toTake),
            );
            unflushedBytes += toTake;
            if (unflushedBytes >= _ioFlushThresholdBytes) {
              await activeSink.flush();
              unflushedBytes = 0;
            }
          }
          offset += toTake;
          remainingBytes -= toTake;
          if (remainingBytes == 0) {
            await closeCurrentSink();
            if (currentTargetName != null && currentOutFile != null) {
              found[currentTargetName] = currentOutFile;
              currentTargetName = null;
              currentOutFile = null;
              if (found.length == targetNames.length) {
                return found;
              }
            }
            currentEntryName = null;
          }
          continue;
        }

        if (paddingBytes > 0) {
          final toSkip = paddingBytes < (chunk.length - offset)
              ? paddingBytes
              : (chunk.length - offset);
          offset += toSkip;
          paddingBytes -= toSkip;
          continue;
        }

        final needed = 512 - headerBuf.length;
        final available = chunk.length - offset;
        final toCopy = needed < available ? needed : available;
        headerBuf.add(Uint8List.sublistView(chunk, offset, offset + toCopy));
        offset += toCopy;

        if (headerBuf.length == 512) {
          final header = headerBuf.takeBytes();
          if (_isZeroBlock(header)) {
            currentEntryName = null;
            continue;
          }

          final rawName = _readCString(header, 0, 100);
          final baseName = p.basename(rawName);
          final size = _parseOctal(header, 124, 12);
          final typeFlag = header[156];
          final isRegularFile =
              typeFlag == 0 || typeFlag == 48; // '\0' or '0'

          remainingBytes = size;
          paddingBytes = (512 - (size % 512)) % 512;
          currentEntryName = baseName.isEmpty ? rawName : baseName;

          if (isRegularFile &&
              targetNames.contains(baseName) &&
              !found.containsKey(baseName)) {
            final outFile = File(p.join(outputDir.path, baseName));
            if (size == 0) {
              await outFile.writeAsBytes(const <int>[], flush: true);
              found[baseName] = outFile;
              currentEntryName = null;
              if (found.length == targetNames.length) {
                return found;
              }
            } else {
              currentTargetName = baseName;
              currentOutFile = outFile;
              currentSink = outFile.openWrite();
              unflushedBytes = 0;
            }
          } else {
            currentTargetName = null;
            currentOutFile = null;
            if (size == 0) {
              currentEntryName = null;
            }
          }
        }
      }
    }

    if (remainingBytes > 0 || paddingBytes > 0 || headerBuf.isNotEmpty) {
      throw FormatException(
        'Truncated tar archive while reading ${currentTargetName ?? currentEntryName ?? "header"}',
      );
    }
  } finally {
    await closeCurrentSink();
  }

  return found;
}

bool _isZeroBlock(Uint8List block) {
  for (final b in block) {
    if (b != 0) return false;
  }
  return true;
}

String _readCString(Uint8List bytes, int start, int length) {
  var end = start;
  final limit = start + length;
  while (end < limit && bytes[end] != 0) {
    end++;
  }
  return String.fromCharCodes(bytes, start, end);
}

int _parseOctal(Uint8List bytes, int start, int length) {
  final str = _readCString(bytes, start, length).trim();
  if (str.isEmpty) return 0;
  return int.tryParse(str, radix: 8) ?? 0;
}
