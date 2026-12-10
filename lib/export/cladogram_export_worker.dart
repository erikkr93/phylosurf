import 'dart:async';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import '../data/taxonomy_database.dart';
import 'cladogram_extractor.dart';
import 'cladogram_layout.dart';
import 'cladogram_models.dart';
import 'cladogram_pdf_renderer.dart';
import 'cladogram_svg_renderer.dart';

/// Result returned after successfully writing a vector PDF or SVG file to disk.
class CladogramPdfExportResult {
  const CladogramPdfExportResult({
    required this.outputPath,
    required this.byteCount,
    required this.stats,
    this.format = CladogramExportFormat.pdf,
  });

  final String outputPath;
  final int byteCount;
  final CladogramSceneStats stats;
  final CladogramExportFormat format;
}

/// Persistent background isolate worker that performs SQLite subtree
/// extraction, cladogram layout computation, and vector PDF generation off the
/// UI thread so the preview and export controls never hang the GUI.
class CladogramExportWorker {
  CladogramExportWorker({
    this.dbPath = '',
    this.inMemoryRepository,
    this.bundledFonts,
  });

  final String dbPath;
  final TaxonomyRepository? inMemoryRepository;
  final CladogramFontBundle? bundledFonts;

  Isolate? _isolate;
  SendPort? _commandPort;
  ReceivePort? _responsePort;
  ReceivePort? _errorPort;
  ReceivePort? _exitPort;
  Completer<void>? _exitCompleter;
  Completer<SendPort?>? _readyCompleter;
  Future<void>? _startFuture;
  Future<void>? _closeFuture;
  bool _isClosed = false;

  int _nextRequestId = 1;
  final Map<int, Completer<CladogramScene?>> _pendingPreviews = {};
  final Map<int, Completer<CladogramPdfExportResult>> _pendingExports = {};

  // Fallback cache when running against an in-memory test repository.
  String? _localCacheKey;
  CladogramExtractionResult? _localCachedExtraction;

  bool get _useIsolate => dbPath.isNotEmpty;

  Future<void> start() {
    if (_isClosed) return Future.value();
    if (!_useIsolate) return Future.value();
    if (_commandPort != null) return Future.value();
    final existing = _startFuture;
    if (existing != null) return existing;
    final future = _spawnIsolate();
    _startFuture = future;
    return future.whenComplete(() {
      if (identical(_startFuture, future)) {
        _startFuture = null;
      }
    });
  }

  Future<void> _spawnIsolate() async {
    final readyCompleter = Completer<SendPort?>();
    _readyCompleter = readyCompleter;
    final exitCompleter = Completer<void>();
    final responsePort = ReceivePort();
    final errorPort = ReceivePort();
    final exitPort = ReceivePort();

    void closePorts() {
      responsePort.close();
      errorPort.close();
      exitPort.close();
    }

    try {
      responsePort.listen((dynamic message) {
        if (message is SendPort) {
          if (_isClosed) {
            message.send(const <String, Object?>{'type': 'close'});
            if (!readyCompleter.isCompleted) readyCompleter.complete(null);
            return;
          }
          if (!readyCompleter.isCompleted) readyCompleter.complete(message);
          return;
        }
        if (message is! Map) return;
        final type = message['type'];
        if (type == 'init_error') {
          if (!readyCompleter.isCompleted) {
            readyCompleter.completeError(
              StateError('${message['error'] ?? 'Worker failed to start'}'),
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

        if (type == 'preview_result') {
          final completer = _pendingPreviews.remove(id);
          if (completer != null && !completer.isCompleted) {
            completer.complete(message['scene'] as CladogramScene?);
          }
        } else if (type == 'preview_superseded') {
          final completer = _pendingPreviews.remove(id);
          if (completer != null && !completer.isCompleted) {
            completer.complete(null);
          }
        } else if (type == 'preview_error') {
          final completer = _pendingPreviews.remove(id);
          if (completer != null && !completer.isCompleted) {
            completer.completeError(
              StateError('${message['error'] ?? 'Preview failed'}'),
            );
          }
        } else if (type == 'export_result') {
          final completer = _pendingExports.remove(id);
          if (completer != null && !completer.isCompleted) {
            completer.complete(message['result'] as CladogramPdfExportResult);
          }
        } else if (type == 'export_error') {
          final completer = _pendingExports.remove(id);
          if (completer != null && !completer.isCompleted) {
            completer.completeError(
              StateError('${message['error'] ?? 'PDF export failed'}'),
            );
          }
        }
      });

      errorPort.listen((dynamic err) {
        if (!readyCompleter.isCompleted) {
          readyCompleter.completeError(StateError('Export worker error: $err'));
        }
        _failAllPending(StateError('Export worker crashed: $err'));
      });

      exitPort.listen((_) {
        if (!exitCompleter.isCompleted) exitCompleter.complete();
        if (!readyCompleter.isCompleted) readyCompleter.complete(null);
        closePorts();
        _commandPort = null;
        _isolate = null;
        _responsePort = null;
        _errorPort = null;
        _exitPort = null;
        _exitCompleter = null;
        if (!_isClosed) {
          _failAllPending(StateError('Export worker exited unexpectedly'));
        }
      });

      Isolate spawned;
      try {
        final fonts = bundledFonts;
        spawned = await Isolate.spawn<_ExportWorkerInit>(
          _exportWorkerMain,
          _ExportWorkerInit(
            dbPath: dbPath,
            replyPort: responsePort.sendPort,
            regularFont: fonts != null
                ? TransferableTypedData.fromList(<Uint8List>[fonts.regular])
                : null,
            italicFont: fonts != null
                ? TransferableTypedData.fromList(<Uint8List>[fonts.italic])
                : null,
            boldFont: fonts != null
                ? TransferableTypedData.fromList(<Uint8List>[fonts.bold])
                : null,
            boldItalicFont: fonts != null
                ? TransferableTypedData.fromList(<Uint8List>[fonts.boldItalic])
                : null,
          ),
          onError: errorPort.sendPort,
          onExit: exitPort.sendPort,
        );
      } catch (e) {
        closePorts();
        rethrow;
      }

      final SendPort? port;
      try {
        port = await readyCompleter.future;
      } catch (_) {
        await exitCompleter.future.timeout(
          const Duration(seconds: 2),
          onTimeout: () => spawned.kill(priority: Isolate.immediate),
        );
        closePorts();
        rethrow;
      }

      if (port == null || _isClosed) {
        if (port != null) {
          port.send(const <String, Object?>{'type': 'close'});
        }
        await exitCompleter.future.timeout(
          const Duration(seconds: 2),
          onTimeout: () => spawned.kill(priority: Isolate.immediate),
        );
        closePorts();
        return;
      }

      _isolate = spawned;
      _commandPort = port;
      _responsePort = responsePort;
      _errorPort = errorPort;
      _exitPort = exitPort;
      _exitCompleter = exitCompleter;
    } finally {
      if (identical(_readyCompleter, readyCompleter)) {
        _readyCompleter = null;
      }
    }
  }

  /// Computes a [CladogramScene] for live preview in the background isolate.
  /// Returns `null` if superseded by a newer preview request or if closed.
  Future<CladogramScene?> computePreview(CladogramExportConfig config) async {
    if (_isClosed) return null;

    if (!_useIsolate) {
      final repo = inMemoryRepository;
      if (repo == null) {
        throw StateError('No taxonomy repository available for preview.');
      }
      await Future<void>.delayed(Duration.zero);
      if (_isClosed) return null;
      final extraction = _extractLocalCached(repo, config);
      return CladogramLayoutEngine.compute(
        extraction: extraction,
        config: config,
      );
    }

    await start();
    final port = _commandPort;
    if (port == null || _isClosed) return null;

    final id = _nextRequestId++;
    final completer = Completer<CladogramScene?>();
    _pendingPreviews[id] = completer;

    port.send(<String, Object?>{
      'type': 'preview',
      'id': id,
      'config': config.toMap(),
    });
    return completer.future;
  }

  /// Computes (or reuses cached) layout and writes a true-vector PDF or SVG
  /// file to [outputPath] inside the background isolate.
  Future<CladogramPdfExportResult> exportToPdf({
    required CladogramExportConfig config,
    required String outputPath,
    CladogramExportFormat format = CladogramExportFormat.pdf,
  }) async {
    if (_isClosed) {
      throw StateError('Export worker has been closed.');
    }

    if (!_useIsolate) {
      final repo = inMemoryRepository;
      if (repo == null) {
        throw StateError('No taxonomy repository available for export.');
      }
      final extraction = _extractLocalCached(repo, config);
      final scene = CladogramLayoutEngine.compute(
        extraction: extraction,
        config: config,
      );
      final bytes = format == CladogramExportFormat.svg
          ? CladogramSvgRenderer.renderToUtf8Bytes(scene)
          : await CladogramPdfRenderer.renderToBytes(
              scene,
              bundledFonts: bundledFonts,
            );
      _writeBytesAtomicallySync(outputPath, bytes);
      return CladogramPdfExportResult(
        outputPath: outputPath,
        byteCount: bytes.length,
        stats: scene.stats,
        format: format,
      );
    }

    await start();
    final port = _commandPort;
    if (port == null || _isClosed) {
      throw StateError('Export worker is not running.');
    }

    final id = _nextRequestId++;
    final completer = Completer<CladogramPdfExportResult>();
    _pendingExports[id] = completer;

    port.send(<String, Object?>{
      'type': 'export',
      'id': id,
      'config': config.toMap(),
      'outputPath': outputPath,
      'format': format.index,
    });
    return completer.future;
  }

  CladogramExtractionResult _extractLocalCached(
    TaxonomyRepository repo,
    CladogramExportConfig config,
  ) {
    final key = config.extractionCacheKey;
    if (_localCacheKey == key && _localCachedExtraction != null) {
      return _localCachedExtraction!;
    }
    final extracted = CladogramExtractor.extract(
      repository: repo,
      config: config,
    );
    _localCacheKey = key;
    _localCachedExtraction = extracted;
    return extracted;
  }

  void _failAllPending(Object error) {
    for (final c in _pendingPreviews.values) {
      if (!c.isCompleted) c.completeError(error);
    }
    _pendingPreviews.clear();
    for (final c in _pendingExports.values) {
      if (!c.isCompleted) c.completeError(error);
    }
    _pendingExports.clear();
  }

  Future<void> close() => _closeFuture ??= _closeInternal();

  Future<void> _closeInternal() async {
    _isClosed = true;
    final readyCompleter = _readyCompleter;
    if (readyCompleter != null && !readyCompleter.isCompleted) {
      readyCompleter.complete(null);
    }
    _localCachedExtraction = null;
    _localCacheKey = null;

    for (final c in _pendingPreviews.values) {
      if (!c.isCompleted) c.complete(null);
    }
    _pendingPreviews.clear();
    for (final c in _pendingExports.values) {
      if (!c.isCompleted) {
        c.completeError(StateError('Export cancelled.'));
      }
    }
    _pendingExports.clear();

    final startFuture = _startFuture;
    if (startFuture != null) {
      await startFuture.catchError((_) {});
    }

    final port = _commandPort;
    _commandPort = null;
    final isolate = _isolate;
    _isolate = null;
    final exitCompleter = _exitCompleter;
    _exitCompleter = null;

    if (port != null) {
      final ackPort = ReceivePort();
      final ackDone = Completer<void>();
      ackPort.listen((_) {
        if (!ackDone.isCompleted) ackDone.complete();
        ackPort.close();
      });
      port.send(<String, Object?>{'type': 'close', 'ack': ackPort.sendPort});
      await ackDone.future.timeout(
        const Duration(seconds: 2),
        onTimeout: ackPort.close,
      );
    }

    if (exitCompleter != null && !exitCompleter.isCompleted) {
      await exitCompleter.future.timeout(
        const Duration(seconds: 2),
        onTimeout: () => isolate?.kill(priority: Isolate.immediate),
      );
    } else {
      isolate?.kill(priority: Isolate.immediate);
    }

    _responsePort?.close();
    _errorPort?.close();
    _exitPort?.close();
    _responsePort = null;
    _errorPort = null;
    _exitPort = null;
  }
}

class _ExportWorkerInit {
  const _ExportWorkerInit({
    required this.dbPath,
    required this.replyPort,
    this.regularFont,
    this.italicFont,
    this.boldFont,
    this.boldItalicFont,
  });

  final String dbPath;
  final SendPort replyPort;
  final TransferableTypedData? regularFont;
  final TransferableTypedData? italicFont;
  final TransferableTypedData? boldFont;
  final TransferableTypedData? boldItalicFont;
}

void _exportWorkerMain(_ExportWorkerInit init) {
  final CladogramFontBundle? workerFonts = (init.regularFont != null &&
          init.italicFont != null &&
          init.boldFont != null &&
          init.boldItalicFont != null)
      ? CladogramFontBundle(
          regular: init.regularFont!.materialize().asUint8List(),
          italic: init.italicFont!.materialize().asUint8List(),
          bold: init.boldFont!.materialize().asUint8List(),
          boldItalic: init.boldItalicFont!.materialize().asUint8List(),
        )
      : null;

  TaxonomyRepository? repo;
  try {
    repo = TaxonomyRepository.openReadOnly(init.dbPath);
    if (!repo.getStatus().exists) {
      repo.close();
      init.replyPort.send(<String, Object?>{
        'type': 'init_error',
        'error': 'Taxonomy database not found at ${init.dbPath}',
      });
      return;
    }
  } catch (e) {
    try {
      repo?.close();
    } catch (_) {}
    init.replyPort.send(<String, Object?>{
      'type': 'init_error',
      'error': '$e',
    });
    return;
  }

  final commandPort = ReceivePort();
  String? cachedKey;
  CladogramExtractionResult? cachedExtraction;
  Map<String, Object?>? pendingPreview;
  var previewDrainScheduled = false;
  var isClosed = false;
  Future<void>? activeExport;

  CladogramExtractionResult extractWithCache(CladogramExportConfig config) {
    final key = config.extractionCacheKey;
    if (cachedKey == key && cachedExtraction != null) {
      return cachedExtraction!;
    }
    final result = CladogramExtractor.extract(
      repository: repo!,
      config: config,
    );
    cachedKey = key;
    cachedExtraction = result;
    return result;
  }

  void drainPendingPreview() {
    previewDrainScheduled = false;
    final msg = pendingPreview;
    pendingPreview = null;
    if (isClosed || msg == null || repo == null) return;

    final id = msg['id'] as int;
    try {
      final config = CladogramExportConfig.fromMap(
        (msg['config'] as Map).cast<String, Object?>(),
      );
      final extraction = extractWithCache(config);
      final scene = CladogramLayoutEngine.compute(
        extraction: extraction,
        config: config,
      );
      init.replyPort.send(<String, Object?>{
        'type': 'preview_result',
        'id': id,
        'scene': scene,
      });
    } catch (e) {
      init.replyPort.send(<String, Object?>{
        'type': 'preview_error',
        'id': id,
        'error': '$e',
      });
    }
  }

  init.replyPort.send(commandPort.sendPort);

  commandPort.listen((dynamic message) async {
    if (message is! Map) return;
    final type = message['type'];

    if (type == 'close') {
      isClosed = true;
      final superseded = pendingPreview;
      pendingPreview = null;
      if (superseded != null) {
        init.replyPort.send(<String, Object?>{
          'type': 'preview_superseded',
          'id': superseded['id'] as int,
        });
      }
      await activeExport?.catchError((_) {});
      cachedExtraction = null;
      repo?.close();
      repo = null;
      commandPort.close();
      final ack = message['ack'] as SendPort?;
      ack?.send(true);
      init.replyPort.send(const <String, Object?>{'type': 'closed'});
      return;
    }

    if (type == 'preview') {
      if (isClosed) return;
      final superseded = pendingPreview;
      if (superseded != null) {
        init.replyPort.send(<String, Object?>{
          'type': 'preview_superseded',
          'id': superseded['id'] as int,
        });
      }
      pendingPreview = Map<String, Object?>.from(message);
      if (!previewDrainScheduled) {
        previewDrainScheduled = true;
        Timer.run(drainPendingPreview);
      }
      return;
    }

    if (type == 'export') {
      if (isClosed || repo == null) return;
      final id = message['id'] as int;
      final exportFuture = () async {
        try {
          final config = CladogramExportConfig.fromMap(
            (message['config'] as Map).cast<String, Object?>(),
          );
          final outputPath = message['outputPath'] as String;
          final format = CladogramExportFormat
              .values[message['format'] as int? ?? 0];
          final extraction = extractWithCache(config);
          final scene = CladogramLayoutEngine.compute(
            extraction: extraction,
            config: config,
          );
          final bytes = format == CladogramExportFormat.svg
              ? CladogramSvgRenderer.renderToUtf8Bytes(scene)
              : await CladogramPdfRenderer.renderToBytes(
                  scene,
                  bundledFonts: workerFonts,
                );
          if (isClosed) {
            throw StateError('Export cancelled.');
          }
          await _writeBytesAtomically(outputPath, bytes);
          init.replyPort.send(<String, Object?>{
            'type': 'export_result',
            'id': id,
            'result': CladogramPdfExportResult(
              outputPath: outputPath,
              byteCount: bytes.length,
              stats: scene.stats,
              format: format,
            ),
          });
        } catch (e) {
          init.replyPort.send(<String, Object?>{
            'type': 'export_error',
            'id': id,
            'error': '$e',
          });
        }
      }();
      activeExport = exportFuture;
      try {
        await exportFuture;
      } finally {
        if (identical(activeExport, exportFuture)) {
          activeExport = null;
        }
      }
    }
  });
}

StateError _sharingViolationError(String outputPath) {
  final fileName = File(outputPath).uri.pathSegments.last;
  return StateError(
    'Cannot overwrite "$fileName" because it is open in another program. '
    'Close it or choose a different file name.',
  );
}

/// Writes [bytes] to [outputPath] atomically via a sibling temporary file when
/// permitted, falling back to a direct write when directory creation or
/// sibling temp files are blocked by an OS sandbox (e.g. macOS Powerbox).
Future<void> writeCladogramBytesAtomically(
  String outputPath,
  Uint8List bytes, {
  Future<void> Function(File tempFile)? beforeTempWriteForTest,
}) async {
  final target = File(outputPath);
  try {
    await target.parent.create(recursive: true);
  } on FileSystemException catch (e) {
    final code = e.osError?.errorCode;
    if (code != 1 && code != 13) {
      rethrow;
    }
  }
  final tempFile = File(
    '$outputPath.tmp.$pid.${DateTime.now().microsecondsSinceEpoch}',
  );
  try {
    if (beforeTempWriteForTest != null) {
      await beforeTempWriteForTest(tempFile);
    }
    await tempFile.writeAsBytes(bytes, flush: true);
    await tempFile.rename(outputPath);
  } on FileSystemException catch (e) {
    if (e.osError?.errorCode == 32) {
      throw _sharingViolationError(outputPath);
    }
    try {
      await target.writeAsBytes(bytes, flush: true);
    } on FileSystemException catch (writeError) {
      if (writeError.osError?.errorCode == 32) {
        throw _sharingViolationError(outputPath);
      }
      rethrow;
    }
  } finally {
    try {
      if (await tempFile.exists()) {
        await tempFile.delete();
      }
    } catch (_) {}
  }
}

Future<void> _writeBytesAtomically(String outputPath, Uint8List bytes) =>
    writeCladogramBytesAtomically(outputPath, bytes);

void _writeBytesAtomicallySync(String outputPath, Uint8List bytes) {
  final target = File(outputPath);
  try {
    target.parent.createSync(recursive: true);
  } on FileSystemException catch (e) {
    final code = e.osError?.errorCode;
    if (code != 1 && code != 13) {
      rethrow;
    }
  }
  final tempFile = File(
    '$outputPath.tmp.$pid.${DateTime.now().microsecondsSinceEpoch}',
  );
  try {
    tempFile.writeAsBytesSync(bytes, flush: true);
    tempFile.renameSync(outputPath);
  } on FileSystemException catch (e) {
    if (e.osError?.errorCode == 32) {
      throw _sharingViolationError(outputPath);
    }
    try {
      target.writeAsBytesSync(bytes, flush: true);
    } on FileSystemException catch (writeError) {
      if (writeError.osError?.errorCode == 32) {
        throw _sharingViolationError(outputPath);
      }
      rethrow;
    }
  } finally {
    try {
      if (tempFile.existsSync()) {
        tempFile.deleteSync();
      }
    } catch (_) {}
  }
}
