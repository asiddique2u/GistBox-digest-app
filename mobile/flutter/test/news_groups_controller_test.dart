import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:gistbox_mobile/data/news_groups_controller.dart';
import 'package:gistbox_mobile/models/digest_record.dart';
import 'package:gistbox_mobile/models/news_group.dart';

import 'news_group_fakes.dart';

void main() {
  const a = 'https://a.com/';
  const b = 'https://b.com/';
  const c = 'https://c.com/';
  late FakeNewsGroupStore store;
  late PendingDigestRepository repository;
  late NewsGroupsController controller;

  NewsGroup news(List<String> urls, {String name = 'News'}) => NewsGroup(
    id: 'news',
    name: name,
    urls: urls,
    detailLevel: DigestDetailLevel.medium,
  );

  setUp(() async {
    store = FakeNewsGroupStore()
      ..groups = [
        news([a, b, c]),
      ];
    repository = PendingDigestRepository();
    controller = NewsGroupsController(
      store: store,
      digestRepository: repository,
    );
    await controller.load();
  });

  test('digests two sources at a time at the group depth', () async {
    controller.refreshGroup('news');

    expect(repository.requested, [a, b]);
    expect(controller.source('news', a).activity, SourceActivity.loading);
    expect(controller.source('news', c).activity, SourceActivity.waiting);

    repository.succeed(b);
    await pumpEventQueue();

    expect(repository.requested, [a, b, c]);
    expect(repository.detailLevels, everyElement(DigestDetailLevel.medium));
    expect(controller.source('news', b).digest, isNotNull);
    expect(controller.isBusy('news'), isTrue);
  });

  test('one failure does not affect the others and can be retried', () async {
    controller.refreshGroup('news');
    repository.fail(a, 'The remote server returned HTTP 403');
    await pumpEventQueue();
    repository
      ..succeed(b)
      ..succeed(c);
    await pumpEventQueue();

    expect(controller.source('news', a).error, contains('403'));
    expect(controller.source('news', b).digest, isNotNull);
    expect(controller.source('news', c).digest, isNotNull);
    expect(controller.isBusy('news'), isFalse);

    controller.refreshSource('news', a);
    repository.succeed(a);
    await pumpEventQueue();

    expect(controller.source('news', a).error, isNull);
    expect(controller.source('news', a).digest, isNotNull);
    expect(store.digests['news']!.keys, unorderedEquals([a, b, c]));
  });

  test('keeps the previous digest when a refresh fails', () async {
    controller.refreshSource('news', a);
    repository.succeed(a, summary: '- Yesterday');
    await pumpEventQueue();

    controller.refreshSource('news', a);
    repository.fail(a, 'Busy');
    await pumpEventQueue();

    expect(controller.source('news', a).digest!.summary, '- Yesterday');
    expect(controller.source('news', a).error, 'Busy');
  });

  test('ignores a refresh of a source that is already loading', () {
    controller
      ..refreshSource('news', a)
      ..refreshSource('news', a);

    expect(repository.requested, [a]);
  });

  test('restores saved digests after a restart', () async {
    controller.refreshSource('news', a);
    repository.succeed(a);
    await pumpEventQueue();

    final restarted = NewsGroupsController(
      store: store,
      digestRepository: repository,
    );
    await restarted.load();

    expect(restarted.source('news', a).digest, isNotNull);
    expect(restarted.lastUpdated('news'), isNotNull);
  });

  test('editing a group drops only the removed sources', () async {
    controller.refreshGroup('news');
    repository
      ..succeed(a)
      ..succeed(b);
    await pumpEventQueue();

    await controller.saveGroup(news([a], name: 'Renamed'));
    repository.succeed(c);
    await pumpEventQueue();

    expect(controller.groups.single.name, 'Renamed');
    expect(store.digests['news']!.keys, [a]);
    expect(controller.isBusy('news'), isFalse);
  });

  test('deleting a group cancels its waiting sources', () async {
    controller.refreshGroup('news');
    await controller.deleteGroup('news');
    repository
      ..succeed(a)
      ..fail(b, 'Busy');
    await pumpEventQueue();

    expect(repository.requested, [a, b]);
    expect(store.groups, isEmpty);
    expect(store.digests, isEmpty);
  });

  test('changes nothing when a group cannot be saved', () async {
    store.failSaving = true;

    await expectLater(
      controller.saveGroup(news([a], name: 'Renamed')),
      throwsA(isA<FileSystemException>()),
    );
    expect(controller.groups.single.name, 'News');

    store.failSaving = false;
    await controller.saveGroup(news([a], name: 'Renamed'));
    expect(controller.groups.single.name, 'Renamed');
  });

  test('reports when digests cannot be kept on the device', () async {
    store.failSaving = true;
    controller.refreshSource('news', a);
    repository.succeed(a);
    await pumpEventQueue();

    expect(controller.source('news', a).digest, isNotNull);
    expect(controller.digestsNotSaved, isTrue);
  });

  test('can start again when saved groups are unreadable', () async {
    store.failLoading = true;
    await controller.load();
    expect(controller.status, GroupsStatus.failed);

    await controller.reset();
    expect(controller.status, GroupsStatus.ready);
    expect(controller.groups, isEmpty);
  });
}
