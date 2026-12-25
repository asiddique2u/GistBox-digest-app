import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:gistbox_mobile/data/backend_hosts.dart';
import 'package:gistbox_mobile/data/gistbox_api.dart';
import 'package:gistbox_mobile/models/digest_record.dart';
import 'package:gistbox_mobile/study/study_api.dart';
import 'package:gistbox_mobile/study/study_models.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

const hosts = 'https://gistbox-api.vercel.app,https://gistbox-api.onrender.com';

http.Response json(Object body, int status, {Map<String, String>? headers}) =>
    http.Response(
      jsonEncode(body),
      status,
      headers: {'content-type': 'application/json', ...?headers},
    );

const urlDigest = {
  'url': 'https://example.com/a',
  'detail_level': 'short',
  'title': 'T',
  'summary': 'S',
};
const pdfDigest = {
  'filename': 'scan.pdf',
  'detail_level': 'short',
  'title': 'T',
  'summary': 'S',
};

void main() {
  test('reads the host list in order and skips bad entries', () {
    final parsed = BackendHosts.parse(
      ' https://a.example , nonsense, ftp://b.example,http://10.0.2.2:8000',
    );
    expect(parsed.bases.map((u) => u.host), ['a.example', '10.0.2.2']);
    expect(BackendHosts.parse('').isConfigured, isFalse);
  });

  test('big uploads skip Vercel, which refuses bodies over 4.5 MB', () {
    final parsed = BackendHosts.parse(hosts);
    expect(parsed.basesFor(1000).length, 2);
    expect(
      parsed.basesFor(5 * 1024 * 1024).single.host,
      'gistbox-api.onrender.com',
    );
  });

  test('a host that is down or unreachable is skipped', () async {
    final seen = <String>[];
    final client = MockClient((request) async {
      seen.add(request.url.host);
      if (request.url.host.endsWith('vercel.app')) {
        throw http.ClientException('Connection refused');
      }
      return json(urlDigest, 200);
    });
    final page = GistBoxApi(baseUrl: hosts, client: client);
    await page.digestUrl(
      url: 'https://example.com/a',
      detailLevel: DigestDetailLevel.short,
    );
    expect(seen, ['gistbox-api.vercel.app', 'gistbox-api.onrender.com']);

    seen.clear();
    final blocked = MockClient((request) async {
      seen.add(request.url.host);
      return request.url.host.endsWith('vercel.app')
          ? http.Response(
              '<html>Waking up</html>',
              503,
              headers: {'content-type': 'text/html'},
            )
          : json({'title': 'Page', 'text': 'Words'}, 200);
    });
    final extracted = await GistBoxStudyApi(
      baseUrl: hosts,
      client: blocked,
    ).extract('https://example.com/b');
    expect(extracted.title, 'Page');
    expect(seen.length, 2);
  });

  test("GistBox's own errors are not retried on another host", () async {
    var calls = 0;
    final client = MockClient((request) async {
      calls++;
      return json({'detail': 'The AI service is busy.'}, 503);
    });
    final api = GistBoxStudyApi(baseUrl: hosts, client: client);
    await expectLater(
      api.research(topic: 'Cells', level: StudyLevel.school),
      throwsA(
        isA<StudyApiException>().having(
          (e) => e.message,
          'message',
          'The AI service is busy.',
        ),
      ),
    );
    expect(calls, 1);
  });

  test('a scanned PDF moves to the host that has OCR', () async {
    final seen = <String>[];
    final client = MockClient((request) async {
      seen.add(request.url.host);
      return request.url.host.endsWith('vercel.app')
          ? json(
              {'detail': 'no OCR'},
              503,
              headers: {'x-gistbox-retry-elsewhere': 'ocr'},
            )
          : json(pdfDigest, 200);
    });
    final record = await GistBoxApi(baseUrl: hosts, client: client).digestPdf(
      fileName: 'scan.pdf',
      bytes: utf8.encode('%PDF-1.4'),
      detailLevel: DigestDetailLevel.short,
    );
    expect(record.title, 'T');
    expect(seen, ['gistbox-api.vercel.app', 'gistbox-api.onrender.com']);
  });
}
