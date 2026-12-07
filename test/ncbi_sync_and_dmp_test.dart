import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:ncbi_taxonomy_explorer/data/dmp_parser.dart';
import 'package:ncbi_taxonomy_explorer/data/models.dart';
import 'package:ncbi_taxonomy_explorer/data/ncbi_sync_service.dart';
import 'package:ncbi_taxonomy_explorer/data/taxonomy_database.dart';
import 'package:path/path.dart' as p;

const _v1NodesDmp = <String>[
  '1\t|\t1\t|\tno rank\t|\t\t|\t8\t|',
  '9606\t|\t1\t|\tspecies\t|\t\t|\t0\t|',
];

const _v1NamesDmp = <String>[
  '1\t|\troot\t|\t\t|\tscientific name\t|',
  '9606\t|\tHomo sapiens\t|\t\t|\tscientific name\t|',
  '9606\t|\thuman\t|\t\t|\tgenbank common name\t|',
];

const _v2NodesDmp = <String>[
  '1\t|\t1\t|\tno rank\t|\t\t|\t8\t|',
  '9606\t|\t1\t|\tspecies\t|\t\t|\t0\t|',
  '9685\t|\t1\t|\tspecies\t|\t\t|\t0\t|',
];

const _v2NamesDmp = <String>[
  '1\t|\troot\t|\t\t|\tscientific name\t|',
  '9606\t|\tHomo sapiens\t|\t\t|\tscientific name\t|',
  '9685\t|\tFelis catus\t|\t\t|\tscientific name\t|',
  '9685\t|\tdomestic cat\t|\t\t|\tgenbank common name\t|',
];

class _FakeHttpClient extends http.BaseClient {
  _FakeHttpClient(this._handler);

  final Future<http.StreamedResponse> Function(http.BaseRequest request)
  _handler;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) {
    return _handler(request);
  }
}

Uint8List _buildTaxdumpTarGz({
  required List<String> nodesLines,
  required List<String> namesLines,
}) {
  final archive = Archive()
    ..addFile(
      ArchiveFile.bytes(
        'nodes.dmp',
        utf8.encode('${nodesLines.join('\n')}\n'),
      ),
    )
    ..addFile(
      ArchiveFile.bytes(
        'names.dmp',
        utf8.encode('${namesLines.join('\n')}\n'),
      ),
    );
  final tarBytes = TarEncoder().encode(archive);
  return Uint8List.fromList(GZipEncoder().encode(tarBytes));
}

Set<String> _listNcbiTempDirs() {
  return Directory.systemTemp
      .listSync()
      .whereType<Directory>()
      .map((d) => d.path)
      .where((dirPath) => p.basename(dirPath).startsWith('ncbi_taxdump_'))
      .toSet();
}

void _exitWithoutDoneIsolate(IsolateBuildArgs _) {
  Isolate.exit();
}

void _crashIsolate(IsolateBuildArgs _) {
  throw UnsupportedError('simulated uncaught isolate failure');
}

Future<Directory> _createManagedTempDir(String prefix) async {
  final dir = await Directory.systemTemp.createTemp(prefix);
  addTearDown(() async {
    if (await dir.exists()) {
      await dir.delete(recursive: true);
    }
  });
  return dir;
}

void _seedV1Database(String dbPath) {
  final repo = TaxonomyRepository.openFile(dbPath);
  try {
    TaxonomyRepository.populateFromLines(
      db: repo.db,
      nodesLines: _v1NodesDmp,
      namesLines: _v1NamesDmp,
      metadata: const {
        'etag': '"v1"',
        'last_modified': 'Mon, 01 Jan 2024 00:00:00 GMT',
      },
    );
  } finally {
    repo.close();
  }
}

void main() {
  group('P1-7: dmp_parser edge cases', () {
    test('handles 3-column CRLF terminators without leaking \\t| or \\r', () {
      final crOnly = parseNodesLine('10\t|\t1\t|\tspecies\t|\r');
      expect(crOnly, isNotNull);
      expect(crOnly!.taxId, 10);
      expect(crOnly.parentTaxId, 1);
      expect(crOnly.rank, 'species');

      final crlf = parseNodesLine('10\t|\t1\t|\tgenus\t|\r\n');
      expect(crlf, isNotNull);
      expect(crlf!.taxId, 10);
      expect(crlf.parentTaxId, 1);
      expect(crlf.rank, 'genus');

      final noTrailingPipeCr = parseNodesLine('10\t|\t1\t|\tfamily\r');
      expect(noTrailingPipeCr, isNotNull);
      expect(noTrailingPipeCr!.rank, 'family');
    });

    test('normalizes empty or whitespace-only rank to "no rank"', () {
      final empty3Col = parseNodesLine('10\t|\t1\t|\t\t|');
      expect(empty3Col, isNotNull);
      expect(empty3Col!.taxId, 10);
      expect(empty3Col.parentTaxId, 1);
      expect(empty3Col.rank, 'no rank');

      final empty3ColCr = parseNodesLine('10\t|\t1\t|\t\t|\r');
      expect(empty3ColCr, isNotNull);
      expect(empty3ColCr!.rank, 'no rank');

      final emptyMultiCol = parseNodesLine('10\t|\t1\t|\t   \t|\t0\t|');
      expect(emptyMultiCol, isNotNull);
      expect(emptyMultiCol!.rank, 'no rank');
    });

    test('parses standard 4+ column NCBI nodes.dmp lines and rejects bad lines', () {
      final fullLine = parseNodesLine(
        '9606\t|\t9605\t|\tspecies\t|\tHS\t|\t9\t|\t0\t|\t1\t|\t0\t|\t1\t|\t1\t|\t1\t|\t0\t|\t\t|',
      );
      expect(fullLine, isNotNull);
      expect(fullLine!.taxId, 9606);
      expect(fullLine.parentTaxId, 9605);
      expect(fullLine.rank, 'species');

      expect(parseNodesLine(''), isNull);
      expect(parseNodesLine('10\t|\t1\t|'), isNull);
      expect(parseNodesLine('abc\t|\t1\t|\tspecies\t|'), isNull);
    });
  });

  group('P1-1: atomic DB swap, isolate cleanup, and crash monitoring', () {
    test(
      'overwrites existing taxonomy.db atomically and cleans temp/sidecar files',
      () async {
        final tempDir = await _createManagedTempDir('phylosurf_p1_1_ok_');
        final dbPath = p.join(tempDir.path, 'taxonomy.db');
        _seedV1Database(dbPath);

        // Pre-seed stale sidecar files to verify swap cleanup removes them.
        await File('$dbPath-wal').writeAsString('stale wal');
        await File('$dbPath-shm').writeAsString('stale shm');
        await File('$dbPath-journal').writeAsString('stale journal');
        await File('$dbPath.bak').writeAsString('stale bak');

        final gzPayload = _buildTaxdumpTarGz(
          nodesLines: _v2NodesDmp,
          namesLines: _v2NamesDmp,
        );
        final client = _FakeHttpClient((request) async {
          return http.StreamedResponse(
            Stream<List<int>>.value(gzPayload),
            200,
            contentLength: gzPayload.length,
            request: request,
            headers: const {
              'etag': '"v2-from-get"',
              'last-modified': 'Tue, 02 Jan 2024 00:00:00 GMT',
            },
          );
        });
        final service = NcbiSyncService(
          taxdumpUrl: 'https://example.invalid/new_taxdump.tar.gz',
          httpClient: client,
        );
        addTearDown(service.dispose);

        final beforeTempDirs = _listNcbiTempDirs();
        final stages = <IngestStage>[];

        final counts = await service.downloadAndBuildDatabase(
          dbPath: dbPath,
          onProgress: (p) => stages.add(p.stage),
          etag: '"v1-stale-head"',
        );

        expect(counts.nodeCount, _v2NodesDmp.length);
        expect(counts.nameCount, _v2NamesDmp.length);
        expect(stages, contains(IngestStage.downloading));
        expect(stages, contains(IngestStage.extracting));
        expect(stages.last, IngestStage.done);

        expect(File(dbPath).existsSync(), isTrue);
        expect(File('$dbPath.bak').existsSync(), isFalse);
        expect(File('$dbPath.staging').existsSync(), isFalse);
        expect(File('$dbPath-wal').existsSync(), isFalse);
        expect(File('$dbPath-shm').existsSync(), isFalse);
        expect(File('$dbPath-journal').existsSync(), isFalse);
        expect(_listNcbiTempDirs().difference(beforeTempDirs), isEmpty);

        final reopened = TaxonomyRepository.openFile(dbPath);
        addTearDown(reopened.close);
        final status = reopened.getStatus();
        expect(status.nodeCount, _v2NodesDmp.length);
        expect(status.etag, '"v2-from-get"');
        expect(status.lastModified, 'Tue, 02 Jan 2024 00:00:00 GMT');
        expect(reopened.getNode(9685)?.scientificName, 'Felis catus');
      },
    );

    test(
      'preserves original taxonomy.db when onBeforeSwap throws or staging rename fails',
      () async {
        final tempDir = await _createManagedTempDir('phylosurf_p1_1_swap_');
        final dbPath = p.join(tempDir.path, 'taxonomy.db');
        _seedV1Database(dbPath);

        final gzPayload = _buildTaxdumpTarGz(
          nodesLines: _v2NodesDmp,
          namesLines: _v2NamesDmp,
        );
        final client = _FakeHttpClient((request) async {
          return http.StreamedResponse(
            Stream<List<int>>.value(gzPayload),
            200,
            contentLength: gzPayload.length,
            request: request,
          );
        });
        final service = NcbiSyncService(
          taxdumpUrl: 'https://example.invalid/new_taxdump.tar.gz',
          httpClient: client,
        );
        addTearDown(service.dispose);

        // 1) Failure inside onBeforeSwap before targetFile is touched.
        final beforeDirs1 = _listNcbiTempDirs();
        await expectLater(
          service.downloadAndBuildDatabase(
            dbPath: dbPath,
            onProgress: (_) {},
            onBeforeSwap: () async {
              throw StateError('Simulated pre-swap failure');
            },
          ),
          throwsA(isA<StateError>()),
        );
        expect(File(dbPath).existsSync(), isTrue);
        expect(File('$dbPath.staging').existsSync(), isFalse);
        expect(File('$dbPath.bak').existsSync(), isFalse);
        expect(_listNcbiTempDirs().difference(beforeDirs1), isEmpty);

        // 2) Failure during stagingFile.rename(dbPath) after targetFile was
        //    moved to taxonomy.db.bak — must restore taxonomy.db from .bak!
        final beforeDirs2 = _listNcbiTempDirs();
        await expectLater(
          service.downloadAndBuildDatabase(
            dbPath: dbPath,
            onProgress: (_) {},
            onBeforeSwap: () async {
              await File('$dbPath.staging').delete();
            },
          ),
          throwsA(isA<FileSystemException>()),
        );

        expect(File(dbPath).existsSync(), isTrue);
        expect(File('$dbPath.bak').existsSync(), isFalse);
        expect(File('$dbPath.staging').existsSync(), isFalse);
        expect(_listNcbiTempDirs().difference(beforeDirs2), isEmpty);

        final restoredRepo = TaxonomyRepository.openFile(dbPath);
        addTearDown(restoredRepo.close);
        final status = restoredRepo.getStatus();
        expect(status.exists, isTrue);
        expect(status.nodeCount, _v1NodesDmp.length);
        expect(status.etag, '"v1"');
        expect(restoredRepo.getNode(9606)?.scientificName, 'Homo sapiens');
        expect(restoredRepo.getNode(9685), isNull);
      },
    );

    test(
      'fails promptly instead of hanging when worker isolate exits without done or crashes',
      () async {
        final tempDir = await _createManagedTempDir('phylosurf_p1_1_iso_');
        final dbPath = p.join(tempDir.path, 'taxonomy.db');
        _seedV1Database(dbPath);

        await expectLater(
          runBuildInIsolate(
            tarGzPath: p.join(tempDir.path, 'unused.tar.gz'),
            workDirPath: tempDir.path,
            stagingDbPath: '$dbPath.staging',
            compactImport: false,
            metadata: const {},
            onProgress: (_) {},
            isolateEntryPoint: _exitWithoutDoneIsolate,
          ),
          throwsA(
            isA<StateError>().having(
              (e) => e.message,
              'message',
              contains('exited before completing'),
            ),
          ),
        );

        await expectLater(
          runBuildInIsolate(
            tarGzPath: p.join(tempDir.path, 'unused.tar.gz'),
            workDirPath: tempDir.path,
            stagingDbPath: '$dbPath.staging',
            compactImport: false,
            metadata: const {},
            onProgress: (_) {},
            isolateEntryPoint: _crashIsolate,
          ),
          throwsA(
            isA<StateError>().having(
              (e) => e.message,
              'message',
              contains('crashed'),
            ),
          ),
        );

        // Also verify end-to-end downloadAndBuildDatabase cleans up workDir
        // and preserves existing taxonomy.db if the worker isolate exits early.
        final gzPayload = _buildTaxdumpTarGz(
          nodesLines: _v2NodesDmp,
          namesLines: _v2NamesDmp,
        );
        final client = _FakeHttpClient((request) async {
          return http.StreamedResponse(
            Stream<List<int>>.value(gzPayload),
            200,
            contentLength: gzPayload.length,
            request: request,
          );
        });
        final service = NcbiSyncService(
          taxdumpUrl: 'https://example.invalid/new_taxdump.tar.gz',
          httpClient: client,
          isolateEntryPoint: _exitWithoutDoneIsolate,
        );
        addTearDown(service.dispose);

        final beforeDirs = _listNcbiTempDirs();
        await expectLater(
          service.downloadAndBuildDatabase(
            dbPath: dbPath,
            onProgress: (_) {},
          ),
          throwsA(isA<StateError>()),
        );
        expect(_listNcbiTempDirs().difference(beforeDirs), isEmpty);

        final repo = TaxonomyRepository.openFile(dbPath);
        addTearDown(repo.close);
        expect(repo.getStatus().etag, '"v1"');
      },
    );
  });

  group('P1-3: timeouts, truncation check, status codes, drain & GET headers', () {
    test('times out stalled connect and stalled stream chunks with TimeoutException', () async {
      final tempDir = await _createManagedTempDir('phylosurf_p1_3_stall_');
      final dbPath = p.join(tempDir.path, 'taxonomy.db');

      // 1) Stalled initial HEAD/GET connection.
      final neverConnected = Completer<http.StreamedResponse>();
      final stalledConnectService = NcbiSyncService(
        taxdumpUrl: 'https://example.invalid/new_taxdump.tar.gz',
        httpClient: _FakeHttpClient((_) => neverConnected.future),
        connectTimeout: const Duration(milliseconds: 50),
        chunkTimeout: const Duration(milliseconds: 50),
      );
      addTearDown(stalledConnectService.dispose);

      await expectLater(
        stalledConnectService.checkForUpdate(
          DatabaseStatus(exists: false, dbPath: dbPath),
        ),
        throwsA(isA<TimeoutException>()),
      );

      // 2) Connected 200 response whose body stream stalls mid-download.
      late final StreamController<List<int>> stalledController;
      stalledController = StreamController<List<int>>(
        onListen: () {
          stalledController.add(const <int>[0x1f, 0x8b, 0x08]);
        },
      );
      addTearDown(() async {
        if (stalledController.hasListener) {
          await stalledController.close();
        }
      });

      final client = _FakeHttpClient((request) async {
        return http.StreamedResponse(
          stalledController.stream,
          200,
          contentLength: 4096,
          request: request,
        );
      });

      final service = NcbiSyncService(
        taxdumpUrl: 'https://example.invalid/new_taxdump.tar.gz',
        httpClient: client,
        connectTimeout: const Duration(milliseconds: 200),
        chunkTimeout: const Duration(milliseconds: 50),
      );
      addTearDown(service.dispose);

      final beforeDirs = _listNcbiTempDirs();
      await expectLater(
        service.downloadAndBuildDatabase(
          dbPath: dbPath,
          onProgress: (_) {},
        ),
        throwsA(isA<TimeoutException>()),
      );
      expect(_listNcbiTempDirs().difference(beforeDirs), isEmpty);
    });

    test('rejects truncated HTTP download when receivedBytes < contentLength', () async {
      final tempDir = await _createManagedTempDir('phylosurf_p1_3_trunc_');
      final dbPath = p.join(tempDir.path, 'taxonomy.db');
      final gzPayload = _buildTaxdumpTarGz(
        nodesLines: _v1NodesDmp,
        namesLines: _v1NamesDmp,
      );
      final halfPayload = gzPayload.sublist(0, gzPayload.length ~/ 2);

      final client = _FakeHttpClient((request) async {
        return http.StreamedResponse(
          Stream<List<int>>.value(halfPayload),
          200,
          contentLength: gzPayload.length,
          request: request,
        );
      });

      final service = NcbiSyncService(
        taxdumpUrl: 'https://example.invalid/new_taxdump.tar.gz',
        httpClient: client,
      );
      addTearDown(service.dispose);

      await expectLater(
        service.downloadAndBuildDatabase(
          dbPath: dbPath,
          onProgress: (_) {},
        ),
        throwsA(
          isA<HttpException>().having(
            (e) => e.message,
            'message',
            contains('Incomplete taxdump download'),
          ),
        ),
      );
      expect(File(dbPath).existsSync(), isFalse);
    });

    test(
      'rejects 302, 404, and 500 in checkForUpdate and drains error streams in downloadAndBuildDatabase',
      () async {
        final tempDir = await _createManagedTempDir('phylosurf_p1_3_http_');
        final dbPath = p.join(tempDir.path, 'taxonomy.db');

        for (final statusCode in const [302, 404, 500]) {
          var drainedChunks = 0;
          var bodyFullyDrained = false;

          Stream<List<int>> trackedErrorStream() async* {
            drainedChunks++;
            yield utf8.encode('part-1-$statusCode');
            drainedChunks++;
            yield utf8.encode('part-2-$statusCode');
            bodyFullyDrained = true;
          }

          final client = _FakeHttpClient((request) async {
            if (request.method == 'HEAD') {
              return http.StreamedResponse(
                const Stream<List<int>>.empty(),
                statusCode,
                request: request,
              );
            }
            return http.StreamedResponse(
              trackedErrorStream(),
              statusCode,
              request: request,
            );
          });

          final service = NcbiSyncService(
            taxdumpUrl: 'https://example.invalid/new_taxdump.tar.gz',
            httpClient: client,
          );

          await expectLater(
            service.checkForUpdate(
              DatabaseStatus(exists: true, dbPath: dbPath, nodeCount: 2),
            ),
            throwsA(isA<HttpException>()),
          );

          await expectLater(
            service.downloadAndBuildDatabase(
              dbPath: dbPath,
              onProgress: (_) {},
            ),
            throwsA(isA<HttpException>()),
          );

          expect(drainedChunks, 2);
          expect(bodyFullyDrained, isTrue);
          service.dispose();
        }
      },
    );

    test(
      'persists GET response etag and last-modified headers ahead of caller fallback values',
      () async {
        final tempDir = await _createManagedTempDir('phylosurf_p1_3_meta_');
        final dbPath = p.join(tempDir.path, 'taxonomy.db');
        final gzPayload = _buildTaxdumpTarGz(
          nodesLines: _v2NodesDmp,
          namesLines: _v2NamesDmp,
        );

        final client = _FakeHttpClient((request) async {
          return http.StreamedResponse(
            Stream<List<int>>.value(gzPayload),
            200,
            contentLength: gzPayload.length,
            request: request,
            headers: const {
              'ETag': '"get-etag-999"',
              'Last-Modified': 'Wed, 15 May 2024 12:30:00 GMT',
            },
          );
        });
        final service = NcbiSyncService(
          taxdumpUrl: 'https://example.invalid/new_taxdump.tar.gz',
          httpClient: client,
        );
        addTearDown(service.dispose);

        await service.downloadAndBuildDatabase(
          dbPath: dbPath,
          onProgress: (_) {},
          etag: '"head-etag-old"',
          lastModified: 'Mon, 01 Jan 2024 00:00:00 GMT',
        );

        final repo = TaxonomyRepository.openFile(dbPath);
        addTearDown(repo.close);
        final status = repo.getStatus();
        expect(status.etag, '"get-etag-999"');
        expect(status.lastModified, 'Wed, 15 May 2024 12:30:00 GMT');
      },
    );
  });

  group('P1-4: extractDmpFilesFromTarGz backpressure and corruption detection', () {
    test(
      'extracts >1 MB target entries and 0-byte entries with full integrity',
      () async {
        final tempDir = await _createManagedTempDir('phylosurf_p1_4_valid_');
        final destDir = Directory(p.join(tempDir.path, 'extracted'))
          ..createSync();

        // Build >1.1 MB nodes.dmp payload to exercise periodic 1 MB sink.flush().
        final bigLine =
            '9606\t|\t9605\t|\tspecies\t|\t${'X' * 120}\t|\t0\t|\n';
        final repeatCount = (1150 * 1024) ~/ bigLine.length;
        final largeNodesBytes = utf8.encode(bigLine * repeatCount);
        expect(largeNodesBytes.length, greaterThan(1024 * 1024));

        final namesBytes = utf8.encode('${_v2NamesDmp.join('\n')}\n');

        final archive = Archive()
          ..addFile(ArchiveFile.bytes('citations.dmp', utf8.encode('ignored')))
          ..addFile(ArchiveFile.bytes('empty.dmp', const <int>[]))
          ..addFile(ArchiveFile.bytes('nodes.dmp', largeNodesBytes))
          ..addFile(ArchiveFile.bytes('names.dmp', namesBytes));

        final tarBytes = TarEncoder().encode(archive);
        final gzBytes = GZipEncoder().encode(tarBytes);
        final tarGzFile = File(p.join(tempDir.path, 'valid.tar.gz'));
        await tarGzFile.writeAsBytes(gzBytes);

        final extracted = await extractDmpFilesFromTarGz(
          tarGzFile: tarGzFile,
          outputDir: destDir,
          targetNames: const {'empty.dmp', 'nodes.dmp', 'names.dmp'},
        );

        expect(
          extracted.keys.toSet(),
          equals(const {'empty.dmp', 'nodes.dmp', 'names.dmp'}),
        );
        expect(await extracted['empty.dmp']!.length(), 0);
        expect(await extracted['nodes.dmp']!.length(), largeNodesBytes.length);
        expect(await extracted['names.dmp']!.length(), namesBytes.length);
        expect(File(p.join(destDir.path, 'citations.dmp')).existsSync(), isFalse);

        // Verify all file handles are closed on Windows.
        destDir.deleteSync(recursive: true);
      },
    );

    test(
      'throws FormatException on tar.gz truncated mid-names.dmp and closes handles',
      () async {
        final tempDir = await _createManagedTempDir('phylosurf_p1_4_trunctar_');
        final destDir = Directory(p.join(tempDir.path, 'extracted'))
          ..createSync();

        final nodesBytes = utf8.encode('${_v1NodesDmp.join('\n')}\n');
        final longNamesLines = List<String>.generate(
          200,
          (i) => '${1000 + i}\t|\tTaxon name $i\t|\t\t|\tscientific name\t|',
        );
        final namesBytes = utf8.encode('${longNamesLines.join('\n')}\n');
        expect(namesBytes.length, greaterThan(4096));

        final archive = Archive()
          ..addFile(ArchiveFile.bytes('nodes.dmp', nodesBytes))
          ..addFile(ArchiveFile.bytes('names.dmp', namesBytes));

        final fullTarBytes = TarEncoder().encode(archive);
        // 512 header + 512 padded nodes.dmp + 512 names.dmp header + 900 bytes
        // of partial names.dmp data (well short of >4096 bytes).
        const cutOffset = 512 + 512 + 512 + 900;
        expect(fullTarBytes.length, greaterThan(cutOffset + 2048));

        final truncatedTarBytes = fullTarBytes.sublist(0, cutOffset);
        final validGzOfTruncatedTar = GZipEncoder().encode(truncatedTarBytes);
        final tarGzFile = File(p.join(tempDir.path, 'truncated_names.tar.gz'));
        await tarGzFile.writeAsBytes(validGzOfTruncatedTar);

        await expectLater(
          extractDmpFilesFromTarGz(
            tarGzFile: tarGzFile,
            outputDir: destDir,
            targetNames: const {'nodes.dmp', 'names.dmp'},
          ),
          throwsA(
            isA<FormatException>().having(
              (e) => e.message,
              'message',
              contains('names.dmp'),
            ),
          ),
        );

        // Windows file lock check: synchronous recursive delete must succeed!
        destDir.deleteSync(recursive: true);
        expect(destDir.existsSync(), isFalse);
      },
    );

    test(
      'throws FormatException on corrupted gzip stream mid-entry and releases Windows file locks',
      () async {
        final tempDir = await _createManagedTempDir('phylosurf_p1_4_badgz_');
        final destDir = Directory(p.join(tempDir.path, 'extracted'))
          ..createSync();

        // Build ~192 KB of high-entropy printable ASCII so compressed gzip size
        // exceeds two 64 KB File.openRead() chunks, guaranteeing nodes.dmp is
        // opened and partially written before hitting corrupted deflate bytes.
        final pseudoRandomNodes = Uint8List(192 * 1024);
        var state = 0x13579BDF;
        for (var i = 0; i < pseudoRandomNodes.length; i++) {
          state ^= (state << 13) & 0xFFFFFFFF;
          state ^= state >> 17;
          state ^= (state << 5) & 0xFFFFFFFF;
          pseudoRandomNodes[i] = 32 + (state % 95);
        }

        final archive = Archive()
          ..addFile(ArchiveFile.bytes('nodes.dmp', pseudoRandomNodes))
          ..addFile(
            ArchiveFile.bytes(
              'names.dmp',
              utf8.encode('${_v1NamesDmp.join('\n')}\n'),
            ),
          );

        final tarBytes = TarEncoder().encode(archive);
        final gzBytes = Uint8List.fromList(gzip.encode(tarBytes));
        expect(gzBytes.length, greaterThan(135 * 1024));

        // Corrupt bytes after the first two 64 KB chunks so nodes.dmp's IOSink
        // is actively open on disk when gzip.decoder throws FormatException.
        for (var i = 132 * 1024; i < gzBytes.length; i++) {
          gzBytes[i] = 0xFF;
        }

        final corruptTarGzFile = File(p.join(tempDir.path, 'corrupt.tar.gz'));
        await corruptTarGzFile.writeAsBytes(gzBytes);

        await expectLater(
          extractDmpFilesFromTarGz(
            tarGzFile: corruptTarGzFile,
            outputDir: destDir,
            targetNames: const {'nodes.dmp', 'names.dmp'},
          ),
          throwsA(isA<FormatException>()),
        );

        expect(File(p.join(destDir.path, 'nodes.dmp')).existsSync(), isTrue);

        // Windows file lock check: synchronous recursive delete must succeed!
        destDir.deleteSync(recursive: true);
        expect(destDir.existsSync(), isFalse);
      },
    );
  });
}
