import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:gistbox_mobile/data/news_groups_controller.dart';
import 'package:gistbox_mobile/models/news_group.dart';
import 'package:gistbox_mobile/sync/drive_api.dart';
import 'package:gistbox_mobile/sync/drive_sync.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'news_group_fakes.dart';
import 'study_fakes.dart';

class FakeAuth implements DriveAuth {
  bool signedIn = false;
  String token = 'token-1';
  final forgotten = <String>[];

  @override
  bool get isConfigured => true;

  @override
  String? get email => signedIn ? 'student@example.com' : null;

  @override
  Future<bool> restore() async => signedIn;

  @override
  Future<void> signIn() async => signedIn = true;

  @override
  Future<void> signOut() async => signedIn = false;

  @override
  Future<String?> accessToken() async => signedIn ? token : null;

  @override
  Future<void> forget(String token) async => forgotten.add(token);
}

class MemoryLedger implements SyncLedgerStore {
  bool signedIn = false;
  Map<String, LedgerEntry> entries = {};

  @override
  Future<({bool signedIn, Map<String, LedgerEntry> entries})> load() async =>
      (signedIn: signedIn, entries: Map.of(entries));

  @override
  Future<void> save({
    required bool signedIn,
    required Map<String, LedgerEntry> entries,
  }) async {
    this.signedIn = signedIn;
    this.entries = Map.of(entries);
  }
}

class DriveFile {
  DriveFile(this.id, this.name, this.data, this.appProperties);

  final String id;
  String name;
  List<int> data;
  Map<String, String> appProperties;

  Object? get json => jsonDecode(utf8.decode(data));
}

/// The Drive REST calls sync makes, kept in memory.
class FakeDrive {
  final files = <String, DriveFile>{};
  final validTokens = {'token-1'};
  var _next = 0;

  DriveFile? named(String name) {
    for (final file in files.values) {
      if (file.name == name) {
        return file;
      }
    }
    return null;
  }

  late final client = MockClient((request) async {
    if (!validTokens.contains(
      request.headers['Authorization']?.replaceFirst('Bearer ', ''),
    )) {
      return http.Response('', 401);
    }
    final path = request.url.path;
    if (request.method == 'GET' && path == '/drive/v3/files') {
      return http.Response(
        jsonEncode({
          'files': [
            for (final file in files.values)
              {
                'id': file.id,
                'name': file.name,
                'appProperties': file.appProperties,
              },
          ],
        }),
        200,
      );
    }
    if (request.method == 'GET' && path.startsWith('/drive/v3/files/')) {
      final file = files[path.split('/').last];
      return file == null
          ? http.Response('', 404)
          : http.Response.bytes(file.data, 200);
    }
    if (request.method == 'DELETE') {
      files.remove(path.split('/').last);
      return http.Response('', 204);
    }
    if (path.startsWith('/upload/drive/v3/files')) {
      expect(request.url.queryParameters['uploadType'], 'multipart');
      final boundary = request.headers['content-type']!.split('boundary=').last;
      final parts = latin1
          .decode(request.bodyBytes)
          .split('--$boundary')
          .where((p) => p.startsWith('\r\n'))
          .map((p) => p.substring(p.indexOf('\r\n\r\n') + 4, p.length - 2))
          .toList();
      final metadata = jsonDecode(utf8.decode(latin1.encode(parts[0])));
      final data = latin1.encode(parts[1]);
      final properties = Map<String, String>.from(
        (metadata as Map)['appProperties'] as Map,
      );
      if (request.method == 'POST') {
        expect(metadata['parents'], ['appDataFolder']);
        final id = 'f${_next++}';
        files[id] = DriveFile(id, metadata['name'] as String, data, properties);
      } else {
        final file = files[path.split('/').last]!
          ..data = data
          ..appProperties = properties;
        file.name = metadata['name'] as String;
      }
      return http.Response('{"id":"x"}', 200);
    }
    return http.Response('', 400);
  });
}

class Phone {
  Phone(this.drive, {DateTime Function()? clock})
    : setup = StudySetup(),
      newsStore = FakeNewsGroupStore() {
    news = NewsGroupsController(
      store: newsStore,
      digestRepository: PendingDigestRepository(),
    );
    sync = DriveSync(
      auth: auth,
      client: drive.client,
      library: setup.library,
      study: setup.controller,
      news: news,
      ledgerStore: ledger,
      clock: clock ?? () => DateTime.fromMillisecondsSinceEpoch(1000),
      delay: const Duration(days: 1),
    );
  }

  final FakeDrive drive;
  final StudySetup setup;
  final FakeNewsGroupStore newsStore;
  late final NewsGroupsController news;
  final auth = FakeAuth();
  final ledger = MemoryLedger();
  late final DriveSync sync;

  Future<void> start() async {
    await news.load();
    await sync.start();
    await sync.signIn();
  }
}

Future<String> addIndexedPdf(Phone phone) async {
  final id = await phone.setup.library.addPdf(
    path: 'x.pdf',
    fileName: 'Biology.pdf',
  );
  await phone.setup.indexed();
  return id;
}

void main() {
  late FakeDrive drive;

  setUp(() => drive = FakeDrive());

  test('uploads documents, packs and news groups in the web format', () async {
    final phone = Phone(drive);
    final docId = await addIndexedPdf(phone);
    final packId = await phone.setup.controller.studyDocument(docId);
    await phone.newsStore.saveGroups([
      NewsGroup(
        id: 'g1',
        name: 'Science',
        urls: const ['https://example.com/'],
      ),
    ]);

    await phone.start();

    expect(phone.sync.error, isNull);
    final docJson = drive.named('doc-$docId.json')!;
    expect(docJson.appProperties, {'updatedAt': '1'});
    final body = docJson.json! as Map<String, Object?>;
    expect(body['version'], 1);
    expect((body['document']! as Map)['id'], docId);
    final document = phone.setup.library.documentById(docId)!;
    expect((body['chunks']! as List).length, document.chunkCount);
    expect((body['chunks']! as List).first, containsPair('p', 1));

    final vectors = drive.named('doc-$docId.f32')!;
    expect(vectors.data.length, document.chunkCount * 256 * 4);
    expect(vectors.appProperties['model'], phone.setup.library.modelId);

    final pack = drive.named('pack-$packId.json')!.json! as Map;
    expect(pack['version'], 1);
    expect((pack['pack'] as Map)['id'], packId);
    final groups = drive.named('news-groups.json')!.json! as Map;
    expect(groups, {
      'version': 1,
      'groups': [
        {
          'id': 'g1',
          'name': 'Science',
          'urls': ['https://example.com/'],
          'detail_level': 'short',
        },
      ],
    });
  });

  test('a second phone gets everything, using the uploaded vectors', () async {
    final first = Phone(drive);
    final docId = await addIndexedPdf(first);
    final packId = await first.setup.controller.studyDocument(docId);
    await first.start();

    final second = Phone(drive);
    await second.start();

    final library = second.setup.library;
    expect(library.documentById(docId)?.title, 'Biology');
    expect(library.isIndexed(docId), isTrue);
    expect(
      second.setup.controller.packById(packId)?.sources.single.documentId,
      docId,
    );
    final hits = await library.search('photosynthesis chlorophyll');
    expect(hits, isNotEmpty);
    // The document, its vectors, the pack and the original PDF.
    expect(drive.files.length, 4);
    expect(
      await library.originalBytes(docId),
      await first.setup.library.originalBytes(docId),
    );
    expect(await library.originalPath(docId), isNotNull);
  });

  test('changes and deletions go both ways, newest first', () async {
    var now = 1000;
    final first = Phone(
      drive,
      clock: () => DateTime.fromMillisecondsSinceEpoch(now),
    );
    final docId = await addIndexedPdf(first);
    final packId = await first.setup.controller.studyDocument(docId);
    await first.start();
    final second = Phone(
      drive,
      clock: () => DateTime.fromMillisecondsSinceEpoch(now),
    );
    await second.start();

    // A change on the second phone reaches the first.
    now = 5000;
    final topic = second.setup.controller.packById(packId)!.outline.first;
    second.setup.controller.setStudied(packId, topic.id, true);
    await Future<void>.delayed(Duration.zero);
    await second.sync.sync();
    expect(
      drive.named('pack-$packId.json')!.appProperties['updatedAt'],
      '5000',
    );
    await first.sync.sync();
    expect(
      first.setup.controller.packById(packId)!.progress[topic.id]?.studied,
      isTrue,
    );

    // Deleting on the first phone removes it from the second.
    now = 9000;
    await first.setup.controller.deletePack(packId);
    await first.sync.sync();
    expect(drive.named('pack-$packId.json')!.appProperties, {
      'updatedAt': '9000',
      'deleted': '1',
    });
    await second.sync.sync();
    expect(second.setup.controller.packById(packId), isNull);
    // The pack was made from an Ask PDF, which stays.
    expect(second.setup.library.documentById(docId), isNotNull);

    now = 12000;
    await first.setup.library.delete(docId);
    await first.sync.sync();
    expect(drive.named('doc-$docId.json')!.appProperties['deleted'], '1');
    expect(drive.named('doc-$docId.f32'), isNull);
    await second.sync.sync();
    expect(second.setup.library.documentById(docId), isNull);
  });

  test('a refused token is replaced once, then sync reports it', () async {
    final phone = Phone(drive);
    await phone.start();
    drive.validTokens.clear();
    await phone.sync.sync();
    expect(phone.auth.forgotten, ['token-1', 'token-1']);
    expect(phone.sync.error, contains('sign-in expired'));

    drive.validTokens.add('token-2');
    phone.auth.token = 'token-2';
    await phone.sync.sync();
    expect(phone.sync.error, isNull);
  });

  test('stays signed out and hidden without a client ID', () async {
    final phone = Phone(drive);
    expect(phone.sync.status, SyncStatus.signedOut);
    await phone.start();
    expect(phone.sync.status, SyncStatus.idle);
    await phone.sync.signOut();
    expect(phone.sync.status, SyncStatus.signedOut);
    expect(phone.ledger.signedIn, isFalse);
  });
}
