import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:gistbox_mobile/data/news_group_store.dart';
import 'package:gistbox_mobile/models/digest_record.dart';
import 'package:gistbox_mobile/models/news_group.dart';

void main() {
  late Directory directory;
  late JsonNewsGroupStore store;

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('gistbox-groups-test');
    store = JsonNewsGroupStore(directoryProvider: () async => directory);
  });

  tearDown(() => directory.delete(recursive: true));

  File file(String name) =>
      File('${directory.path}${Platform.pathSeparator}$name');

  test('starts with no groups or digests', () async {
    expect(await store.loadGroups(), isEmpty);
    expect(await store.loadDigests(), isEmpty);
  });

  test('persists groups and their latest digests', () async {
    final group = NewsGroup(
      id: 'a',
      name: 'أخبار العرب',
      urls: ['https://www.aljazeera.com/', 'https://gulfnews.com/'],
      detailLevel: DigestDetailLevel.medium,
    );
    final digest = DigestRecord(
      url: 'https://gulfnews.com/',
      detailLevel: DigestDetailLevel.medium,
      title: 'Top news',
      summary: '- Headline',
      savedAt: DateTime.utc(2026, 12, 20),
    );

    await store.saveGroups([group]);
    await store.saveDigests({
      'a': {'https://gulfnews.com/': digest},
    });

    final reloaded = JsonNewsGroupStore(
      directoryProvider: () async => directory,
    );
    expect((await reloaded.loadGroups()).single.toJson(), group.toJson());
    expect(await reloaded.loadDigests(), {
      'a': {'https://gulfnews.com/': digest},
    });
  });

  test('reports corrupt groups instead of treating them as empty', () async {
    for (final contents in [
      '{broken',
      '[]',
      '{"version":1,"groups":[{"id":"a"}]}',
    ]) {
      await file('news_groups.json').writeAsString(contents);
      await expectLater(store.loadGroups(), throwsFormatException);
    }
  });

  test('recovers groups from the backup of an interrupted write', () async {
    await store.saveGroups([
      NewsGroup(id: 'a', name: 'News', urls: ['https://ndtv.com/']),
    ]);
    await file('news_groups.json').rename(file('news_groups.json.bak').path);

    expect((await store.loadGroups()).single.name, 'News');

    await store.saveGroups([]);
    expect(await store.loadGroups(), isEmpty);
  });
}
