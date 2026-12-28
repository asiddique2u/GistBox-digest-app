import 'dart:async';
import 'dart:io';

import 'package:gistbox_mobile/data/gistbox_api.dart';
import 'package:gistbox_mobile/data/news_group_store.dart';
import 'package:gistbox_mobile/models/digest_record.dart';
import 'package:gistbox_mobile/models/news_group.dart';

DigestRecord sampleDigest(String url, {String summary = '- Sample headline'}) =>
    DigestRecord(
      url: url,
      detailLevel: DigestDetailLevel.short,
      title: 'Top news',
      summary: summary,
      savedAt: DateTime.now().toUtc(),
    );

class FakeNewsGroupStore implements NewsGroupStore {
  List<NewsGroup> groups = [];
  GroupDigests digests = {};
  bool failLoading = false;
  bool failSaving = false;

  @override
  Future<List<NewsGroup>> loadGroups() async =>
      failLoading ? throw const FormatException() : groups;

  @override
  Future<void> saveGroups(List<NewsGroup> groups) async {
    if (failSaving) {
      throw const FileSystemException();
    }
    this.groups = groups;
  }

  @override
  Future<GroupDigests> loadDigests() async => digests;

  @override
  Future<void> saveDigests(GroupDigests digests) async {
    if (failSaving) {
      throw const FileSystemException();
    }
    this.digests = digests;
  }
}

/// Leaves every request open until the test finishes it.
class PendingDigestRepository implements DigestRepository {
  final pending = <String, Completer<DigestRecord>>{};
  final requested = <String>[];
  final detailLevels = <DigestDetailLevel>[];

  @override
  Future<DigestRecord> digestUrl({
    required String url,
    required DigestDetailLevel detailLevel,
  }) {
    requested.add(url);
    detailLevels.add(detailLevel);
    return (pending[url] = Completer()).future;
  }

  void succeed(String url, {String summary = '- Sample headline'}) =>
      pending.remove(url)!.complete(sampleDigest(url, summary: summary));

  void fail(String url, String message) =>
      pending.remove(url)!.completeError(DigestApiException(message));

  @override
  Future<DigestRecord> digestPdf({
    required String fileName,
    required List<int> bytes,
    required DigestDetailLevel detailLevel,
  }) => throw UnimplementedError();

  @override
  Future<DigestRecord> digestText({
    required String fileName,
    required String text,
    required DigestDetailLevel detailLevel,
    String? note,
  }) => throw UnimplementedError();
}
