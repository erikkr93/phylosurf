import 'dart:async';
import 'dart:isolate';

import '../data/models.dart';
import '../data/taxonomy_database.dart';
import '../scanner/ocr_models.dart';

/// Persistent background isolate for non-blocking SQLite fuzzy search.
class SearchWorker {
  Isolate? _isolate;
  SendPort? _commandPort;
  ReceivePort? _responsePort;
  ReceivePort? _errorPort;
  ReceivePort? _exitPort;
  Completer<void>? _exitCompleter;
  Completer<SendPort?>? _readyCompleter;
  Future<void>? _inFlightStart;
  Future<void>? _inFlightClose;
  final Map<int, Completer<List<SearchResult>>> _pending = {};
  final Map<int, Completer<List<ScannedTaxonMatch>>> _pendingScans = {};
  int _nextRequestId = 1;
  int _generation = 0;
  bool _isClosing = false;

  bool get isRunning => _commandPort != null && !_isClosing;

  Future<void> start(String dbPath) async {
    final gen = ++_generation;
    final pendingClose = _inFlightClose;
    if (pendingClose != null) {
      await pendingClose;
    }
    if (gen != _generation) {
      return;
    }

    _isClosing = false;
    await _shutdownActiveResources();
    if (gen != _generation || _isClosing) {
      return;
    }

    final startFuture = _spawnForGeneration(dbPath, gen);
    _inFlightStart = startFuture;
    try {
      await startFuture;
    } finally {
      if (identical(_inFlightStart, startFuture)) {
        _inFlightStart = null;
      }
    }
  }

  Future<void> _spawnForGeneration(String dbPath, int gen) async {
    final readyCompleter = Completer<SendPort?>();
    _readyCompleter = readyCompleter;
    final exitCompleter = Completer<void>();
    final responsePort = ReceivePort();
    final errorPort = ReceivePort();
    final exitPort = ReceivePort();

    void closeLocalPorts() {
      responsePort.close();
      errorPort.close();
      exitPort.close();
    }

    responsePort.listen((message) {
      if (message is SendPort) {
        if (gen != _generation || _isClosing) {
          message.send(const <String, Object?>{'type': 'close'});
          if (!readyCompleter.isCompleted) {
            readyCompleter.complete(null);
          }
          return;
        }
        if (!readyCompleter.isCompleted) {
          readyCompleter.complete(message);
        }
        return;
      }
      if (message is Map) {
        final type = message['type'];
        if (type == 'init_error') {
          if (!readyCompleter.isCompleted) {
            readyCompleter.complete(null);
          }
          return;
        }
        if (type == 'closed') {
          responsePort.close();
          return;
        }
        final id = message['id'] as int?;
        if (id == null) return;
        if (type == 'scan_result' || type == 'scan_error') {
          final scanCompleter = _pendingScans.remove(id);
          if (scanCompleter == null || scanCompleter.isCompleted) return;
          if (type == 'scan_result') {
            final raw = (message['results'] as List).cast<List<Object?>>();
            scanCompleter.complete(
              raw.map(ScannedTaxonMatch.fromWire).toList(),
            );
          } else {
            scanCompleter.completeError(StateError(message['error'] as String));
          }
          return;
        }
        final completer = _pending.remove(id);
        if (completer == null || completer.isCompleted) return;

        if (type == 'result') {
          final raw = (message['results'] as List).cast<List<Object?>>();
          final results = raw
              .map(
                (r) => SearchResult(
                  taxId: r[0] as int,
                  matchedName: r[1] as String,
                  nameClass: r[2] as String,
                  scientificName: r[3] as String,
                  rank: r[4] as String,
                  score: r[5] as double,
                ),
              )
              .toList();
          completer.complete(results);
        } else if (type == 'error') {
          completer.completeError(StateError(message['error'] as String));
        }
      }
    });

    errorPort.listen((dynamic errData) {
      if (!readyCompleter.isCompleted) {
        readyCompleter.complete(null);
      }
      if (gen == _generation) {
        _commandPort = null;
        if (!_isClosing && (_pending.isNotEmpty || _pendingScans.isNotEmpty)) {
          final desc = errData is List && errData.isNotEmpty
              ? '${errData.first}'
              : '$errData';
          _failAllPending(StateError('Search worker crashed: $desc'));
        }
      }
    });

    exitPort.listen((_) {
      if (!exitCompleter.isCompleted) {
        exitCompleter.complete();
      }
      if (!readyCompleter.isCompleted) {
        readyCompleter.complete(null);
      }
      closeLocalPorts();
      if (gen == _generation) {
        _commandPort = null;
        _isolate = null;
        _responsePort = null;
        _errorPort = null;
        _exitPort = null;
        _exitCompleter = null;
        if (identical(_readyCompleter, readyCompleter)) {
          _readyCompleter = null;
        }
        if (!_isClosing && (_pending.isNotEmpty || _pendingScans.isNotEmpty)) {
          _failAllPending(StateError('Search worker exited unexpectedly'));
        }
      }
    });

    Isolate spawned;
    try {
      spawned = await Isolate.spawn<_WorkerInit>(
        _searchWorkerMain,
        _WorkerInit(dbPath: dbPath, replyPort: responsePort.sendPort),
        onError: errorPort.sendPort,
        onExit: exitPort.sendPort,
      );
    } catch (_) {
      if (!readyCompleter.isCompleted) {
        readyCompleter.complete(null);
      }
      if (identical(_readyCompleter, readyCompleter)) {
        _readyCompleter = null;
      }
      closeLocalPorts();
      return;
    }

    final port = await readyCompleter.future;
    if (identical(_readyCompleter, readyCompleter)) {
      _readyCompleter = null;
    }

    if (port == null || gen != _generation || _isClosing) {
      if (port != null) {
        await _sendCloseWithAck(port);
      }
      await exitCompleter.future.timeout(
        const Duration(seconds: 2),
        onTimeout: () {
          spawned.kill(priority: Isolate.immediate);
        },
      );
      if (!exitCompleter.isCompleted) {
        await exitCompleter.future.timeout(
          const Duration(milliseconds: 500),
          onTimeout: () {},
        );
      }
      closeLocalPorts();
      return;
    }

    _isolate = spawned;
    _commandPort = port;
    _responsePort = responsePort;
    _errorPort = errorPort;
    _exitPort = exitPort;
    _exitCompleter = exitCompleter;
  }

  Future<List<SearchResult>> search({
    required String query,
    required NameFilter filter,
    required bool hideNonSpecific,
    required bool hideSubspecies,
    int limit = 40,
  }) {
    final port = _commandPort;
    if (port == null || _isClosing) {
      return Future.value(const []);
    }
    final id = _nextRequestId++;
    final completer = Completer<List<SearchResult>>();
    _pending[id] = completer;

    port.send(<String, Object?>{
      'type': 'search',
      'id': id,
      'query': query,
      'filter': filter.index,
      'hideNonSpecific': hideNonSpecific,
      'hideSubspecies': hideSubspecies,
      'limit': limit,
    });
    return completer.future;
  }

  Future<List<ScannedTaxonMatch>> resolveScannedCandidates({
    required List<ScanLookupQuery> queries,
    required bool hideNonSpecific,
    required bool hideSubspecies,
  }) {
    if (queries.isEmpty) {
      return Future.value(const []);
    }
    final port = _commandPort;
    if (port == null || _isClosing) {
      return Future.value(const []);
    }
    final id = _nextRequestId++;
    final completer = Completer<List<ScannedTaxonMatch>>();
    _pendingScans[id] = completer;

    port.send(<String, Object?>{
      'type': 'scan_resolve',
      'id': id,
      'queries': queries.map((q) => q.toWire()).toList(growable: false),
      'hideNonSpecific': hideNonSpecific,
      'hideSubspecies': hideSubspecies,
    });
    return completer.future;
  }

  void _failAllPending(Object error) {
    if (_pending.isNotEmpty) {
      final pendingList = _pending.values.toList();
      _pending.clear();
      for (final c in pendingList) {
        if (!c.isCompleted) {
          c.completeError(error);
        }
      }
    }
    if (_pendingScans.isNotEmpty) {
      final pendingScanList = _pendingScans.values.toList();
      _pendingScans.clear();
      for (final c in pendingScanList) {
        if (!c.isCompleted) {
          c.completeError(error);
        }
      }
    }
  }

  Future<void> close() {
    _isClosing = true;
    _generation++;
    final ready = _readyCompleter;
    _readyCompleter = null;
    if (ready != null && !ready.isCompleted) {
      ready.complete(null);
    }
    final existing = _inFlightClose;
    if (existing != null) {
      return existing;
    }
    late final Future<void> closeFuture;
    closeFuture = _shutdownActiveResources().whenComplete(() {
      if (identical(_inFlightClose, closeFuture)) {
        _inFlightClose = null;
      }
    });
    _inFlightClose = closeFuture;
    return closeFuture;
  }

  Future<void> _sendCloseWithAck(SendPort port) async {
    final done = Completer<void>();
    final ackPort = ReceivePort();
    ackPort.listen((_) {
      if (!done.isCompleted) done.complete();
      ackPort.close();
    });
    port.send(<String, Object?>{'type': 'close', 'ack': ackPort.sendPort});
    await done.future.timeout(
      const Duration(seconds: 2),
      onTimeout: ackPort.close,
    );
  }

  Future<void> _shutdownActiveResources() async {
    for (final c in _pending.values) {
      if (!c.isCompleted) c.complete(const []);
    }
    _pending.clear();
    for (final c in _pendingScans.values) {
      if (!c.isCompleted) c.complete(const []);
    }
    _pendingScans.clear();

    final ready = _readyCompleter;
    _readyCompleter = null;
    if (ready != null && !ready.isCompleted) {
      ready.complete(null);
    }

    final priorStart = _inFlightStart;
    if (priorStart != null) {
      try {
        await priorStart;
      } catch (_) {}
    }

    final port = _commandPort;
    _commandPort = null;
    final isolate = _isolate;
    _isolate = null;
    final exitCompleter = _exitCompleter;
    _exitCompleter = null;
    final responsePort = _responsePort;
    _responsePort = null;
    final errorPort = _errorPort;
    _errorPort = null;
    final exitPort = _exitPort;
    _exitPort = null;

    if (port != null) {
      await _sendCloseWithAck(port);
    }
    if (exitCompleter != null && !exitCompleter.isCompleted) {
      await exitCompleter.future.timeout(
        const Duration(seconds: 2),
        onTimeout: () {
          isolate?.kill(priority: Isolate.immediate);
        },
      );
    } else {
      isolate?.kill(priority: Isolate.immediate);
    }

    responsePort?.close();
    errorPort?.close();
    exitPort?.close();
  }
}

class _WorkerInit {
  const _WorkerInit({required this.dbPath, required this.replyPort});

  final String dbPath;
  final SendPort replyPort;
}

void _searchWorkerMain(_WorkerInit init) {
  TaxonomyRepository? repo;
  try {
    repo = TaxonomyRepository.openReadOnly(init.dbPath);
    if (!repo.getStatus().exists) {
      repo.close();
      init.replyPort.send(<String, Object?>{
        'type': 'init_error',
        'error': 'Database is missing or invalid: ${init.dbPath}',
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
  Map<String, Object?>? pendingSearch;
  Map<String, Object?>? pendingScan;
  var drainSearchScheduled = false;
  var drainScanScheduled = false;
  var isClosed = false;

  void drainPendingSearch() {
    drainSearchScheduled = false;
    final msg = pendingSearch;
    pendingSearch = null;
    if (isClosed || msg == null) return;

    final id = msg['id'] as int;
    try {
      final r = repo;
      if (r == null) {
        init.replyPort.send(<String, Object?>{
          'type': 'result',
          'id': id,
          'results': const <List<Object?>>[],
        });
        return;
      }
      final results = r.fuzzySearch(
        msg['query'] as String,
        filter: NameFilter.values[msg['filter'] as int],
        hideNonSpecific: msg['hideNonSpecific'] as bool,
        hideSubspecies: msg['hideSubspecies'] as bool,
        limit: msg['limit'] as int,
      );
      init.replyPort.send(<String, Object?>{
        'type': 'result',
        'id': id,
        'results': results
            .map(
              (x) => <Object?>[
                x.taxId,
                x.matchedName,
                x.nameClass,
                x.scientificName,
                x.rank,
                x.score,
              ],
            )
            .toList(),
      });
    } catch (e) {
      init.replyPort.send(<String, Object?>{
        'type': 'error',
        'id': id,
        'error': '$e',
      });
    }
  }

  void drainPendingScan() {
    drainScanScheduled = false;
    final msg = pendingScan;
    pendingScan = null;
    if (isClosed || msg == null) return;

    final id = msg['id'] as int;
    try {
      final r = repo;
      if (r == null) {
        init.replyPort.send(<String, Object?>{
          'type': 'scan_result',
          'id': id,
          'results': const <List<Object?>>[],
        });
        return;
      }
      final rawQueries = (msg['queries'] as List).cast<List<Object?>>();
      final queries =
          rawQueries.map(ScanLookupQuery.fromWire).toList(growable: false);
      final results = r.resolveScannedCandidates(
        queries,
        hideNonSpecific: msg['hideNonSpecific'] as bool,
        hideSubspecies: msg['hideSubspecies'] as bool,
      );
      init.replyPort.send(<String, Object?>{
        'type': 'scan_result',
        'id': id,
        'results': results.map((x) => x.toWire()).toList(growable: false),
      });
    } catch (e) {
      init.replyPort.send(<String, Object?>{
        'type': 'scan_error',
        'id': id,
        'error': '$e',
      });
    }
  }

  init.replyPort.send(commandPort.sendPort);

  commandPort.listen((message) {
    if (message is! Map) return;
    final type = message['type'];

    if (type == 'close') {
      isClosed = true;
      final supersededSearch = pendingSearch;
      pendingSearch = null;
      if (supersededSearch != null) {
        init.replyPort.send(<String, Object?>{
          'type': 'result',
          'id': supersededSearch['id'] as int,
          'results': const <List<Object?>>[],
        });
      }
      final supersededScan = pendingScan;
      pendingScan = null;
      if (supersededScan != null) {
        init.replyPort.send(<String, Object?>{
          'type': 'scan_result',
          'id': supersededScan['id'] as int,
          'results': const <List<Object?>>[],
        });
      }
      repo?.close();
      repo = null;
      commandPort.close();
      final ack = message['ack'] as SendPort?;
      ack?.send(true);
      init.replyPort.send(const <String, Object?>{'type': 'closed'});
      return;
    }

    if (type == 'search') {
      if (isClosed) return;
      final superseded = pendingSearch;
      if (superseded != null) {
        init.replyPort.send(<String, Object?>{
          'type': 'result',
          'id': superseded['id'] as int,
          'results': const <List<Object?>>[],
        });
      }
      pendingSearch = Map<String, Object?>.from(message);
      if (!drainSearchScheduled) {
        drainSearchScheduled = true;
        Timer.run(drainPendingSearch);
      }
      return;
    }

    if (type == 'scan_resolve') {
      if (isClosed) return;
      final superseded = pendingScan;
      if (superseded != null) {
        init.replyPort.send(<String, Object?>{
          'type': 'scan_result',
          'id': superseded['id'] as int,
          'results': const <List<Object?>>[],
        });
      }
      pendingScan = Map<String, Object?>.from(message);
      if (!drainScanScheduled) {
        drainScanScheduled = true;
        Timer.run(drainPendingScan);
      }
    }
  });
}
