import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:gistbox_mobile/rag/chat_api.dart';
import 'package:gistbox_mobile/study/study_api.dart';
import 'package:gistbox_mobile/study/study_models.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

GistBoxStudyApi _api(Future<http.Response> Function(http.Request) handler) =>
    GistBoxStudyApi(
      baseUrl: 'https://api.example',
      client: MockClient(handler),
    );

http.Response _json(Object body, [int status = 200]) => http.Response(
  jsonEncode(body),
  status,
  headers: {'content-type': 'application/json; charset=utf-8'},
);

void main() {
  group('GistBoxStudyApi', () {
    test('research sends the topic and files and reads the pack', () async {
      late Map<String, Object?> sent;
      final api = _api((request) async {
        expect(request.url.path, '/research');
        sent = jsonDecode(request.body) as Map<String, Object?>;
        return _json({
          'topic': 'Photosynthesis',
          'level': 'school',
          'outline': [
            {'id': 't1', 'title': 'Light', 'summary': 'Catching light'},
            {'id': 't2'},
          ],
          'sources': [
            {
              'url': 'https://a.org/n.pdf',
              'title': 'Notes',
              'kind': 'pdf',
              'topic_ids': ['t1'],
              'reason': 'Good',
            },
            {'url': 42},
          ],
          'notice': 'Reduced search: limit used up.',
        });
      });

      final result = await api.research(
        topic: 'Photosynthesis',
        level: StudyLevel.school,
        documents: const [DocumentHint(title: 'n', excerpt: 'e')],
      );

      expect(sent['level'], 'school');
      expect((sent['documents']! as List).single, {
        'title': 'n',
        'excerpt': 'e',
      });
      expect(result.outline.single.title, 'Light');
      expect(result.sources.single.isPdf, isTrue);
      expect(result.sources.single.topicIds, ['t1']);
      expect(result.notice, 'Reduced search: limit used up.');
    });

    test('research without a notice has none', () async {
      final api = _api(
        (_) async => _json({
          'outline': [
            {'id': 't1', 'title': 'Light', 'summary': ''},
          ],
          'sources': <Object?>[],
          'notice': null,
        }),
      );
      final result = await api.research(
        topic: 'Photosynthesis',
        level: StudyLevel.school,
      );
      expect(result.notice, isNull);
    });

    test('shows the server message on errors', () async {
      final api = _api(
        (_) async =>
            _json({'detail': "You have used today's web searches."}, 429),
      );
      await expectLater(
        api.research(topic: 'Algebra', level: StudyLevel.school),
        throwsA(
          isA<StudyApiException>().having(
            (e) => e.message,
            'message',
            contains("today's web searches"),
          ),
        ),
      );
    });

    test('an older server without study packs says so', () async {
      final api = _api((_) async => _json({'detail': 'Not Found'}, 404));
      await expectLater(
        api.research(topic: 'Algebra', level: StudyLevel.school),
        throwsA(
          isA<StudyApiException>().having(
            (e) => e.message,
            'message',
            contains('not been updated for study packs'),
          ),
        ),
      );
    });

    test('a hosting error page reads as busy', () async {
      final api = _api(
        (_) async => http.Response('<html>Bad gateway</html>', 502),
      );
      await expectLater(
        api.extract('https://a.org'),
        throwsA(
          isA<StudyApiException>().having(
            (e) => e.message,
            'message',
            contains('busy'),
          ),
        ),
      );
    });

    test('extract tells web pages and PDFs apart', () async {
      final api = _api((request) async {
        final url = (jsonDecode(request.body) as Map)['url'];
        return url == 'https://a.org/x.pdf'
            ? _json({'url': url, 'kind': 'pdf', 'title': '', 'text': ''})
            : _json({
                'url': url,
                'kind': 'web',
                'title': 'Cells',
                'text': 'Body',
              });
      });
      expect((await api.extract('https://a.org/x.pdf')).isPdf, isTrue);
      final page = await api.extract('https://a.org/cells');
      expect((page.isPdf, page.title, page.text), (false, 'Cells', 'Body'));
    });

    test('quiz sends passages and keeps only well-formed questions', () async {
      late Map<String, Object?> sent;
      final api = _api((request) async {
        sent = jsonDecode(request.body) as Map<String, Object?>;
        return _json({
          'questions': [
            {
              'question': 'Why?',
              'options': ['a', 'b', 'c', 'd'],
              'answer': 2,
              'explanation': 'Because.',
              'passage_id': 1,
            },
            {
              'question': 'Three options?',
              'options': ['a', 'b', 'c'],
              'answer': 0,
              'passage_id': 1,
            },
          ],
        });
      });
      final drafts = await api.quiz(
        topic: 'Light',
        level: StudyLevel.university,
        passages: const [
          ChatPassage(id: 1, document: 'Notes', page: 3, text: 'Text'),
        ],
        avoid: const ['Old?'],
      );
      expect(sent['avoid'], ['Old?']);
      expect((sent['passages']! as List).single, containsPair('page', 3));
      expect(drafts.single.answer, 2);
    });
  });

  test('extract sends the page the phone downloaded', () async {
    late Map<String, Object?> sent;
    final api = _api((request) async {
      sent = jsonDecode(request.body) as Map<String, Object?>;
      return _json({'url': 'https://a.org', 'kind': 'web', 'text': 'Body'});
    });
    await api.extract('https://a.org', html: '<p>Hi</p>');
    expect(sent, {'url': 'https://a.org', 'html': '<p>Hi</p>'});
    await api.extract('https://a.org');
    expect(sent, {'url': 'https://a.org'});
  });

  test('trimPageHtml drops scripts, styles and inline images', () {
    final trimmed = trimPageHtml(
      '<html><head><style>p{}</style><SCRIPT type="x">var a = "</p>";'
      '</script></head><body><!-- note --><p>Cells divide.</p>'
      '<img src="data:image/png;base64,AAAA"><svg><path/></svg></body></html>',
    );
    expect(trimmed, contains('<p>Cells divide.</p>'));
    expect(trimmed, isNot(contains('var a')));
    expect(trimmed, isNot(contains('p{}')));
    expect(trimmed, isNot(contains('note')));
    expect(trimmed, isNot(contains('AAAA')));
    expect(trimmed, isNot(contains('<path')));
    expect(trimPageHtml('x' * 50, maxChars: 10), hasLength(10));
  });

  group('HttpPdfDownloader.downloadPage', () {
    HttpPdfDownloader downloader(
      List<int> body,
      Map<String, String> headers, [
      int status = 200,
      void Function(http.BaseRequest)? onRequest,
    ]) => HttpPdfDownloader(
      client: MockClient.streaming((request, _) async {
        onRequest?.call(request);
        return http.StreamedResponse(
          Stream.value(body),
          status,
          headers: headers,
        );
      }),
      temporaryDirectory: () async => Directory.systemTemp,
    );

    test('returns the trimmed page and looks like a browser', () async {
      late http.BaseRequest seen;
      final html = await downloader(
        utf8.encode('<p>Zellteilung</p><script>x()</script>'),
        {'content-type': 'text/html; charset=utf-8'},
        200,
        (request) => seen = request,
      ).downloadPage('https://de.example/zelle#oben');
      expect(html, '<p>Zellteilung</p> ');
      expect(seen.url.hasFragment, isFalse);
      expect(seen.headers['user-agent'], contains('GistBox'));
    });

    test('says when the link is a PDF or the site refuses', () async {
      await expectLater(
        downloader(utf8.encode('%PDF-'), {
          'content-type': 'application/pdf',
        }).downloadPage('https://a.org/x'),
        throwsA(
          isA<SourceDownloadException>().having((e) => e.isPdf, 'isPdf', true),
        ),
      );
      await expectLater(
        downloader(utf8.encode('no'), {
          'content-type': 'text/html',
        }, 403).downloadPage('https://a.org/x'),
        throwsA(
          isA<SourceDownloadException>()
              .having((e) => e.message, 'message', contains('403'))
              .having((e) => e.isPdf, 'isPdf', false),
        ),
      );
    });
  });

  group('HttpPdfDownloader', () {
    late Directory directory;

    setUp(() async => directory = await Directory.systemTemp.createTemp('dl-'));
    tearDown(() => directory.delete(recursive: true));

    HttpPdfDownloader downloader(http.Client client) => HttpPdfDownloader(
      client: client,
      temporaryDirectory: () async => directory,
      maxBytes: 100,
    );

    MockClient streaming(
      List<int> body,
      Map<String, String> headers, [
      int status = 200,
    ]) => MockClient.streaming(
      (request, _) async =>
          http.StreamedResponse(Stream.value(body), status, headers: headers),
    );

    test('saves a PDF without the #page fragment in the request', () async {
      late Uri requested;
      final client = MockClient.streaming((request, _) async {
        requested = request.url;
        return http.StreamedResponse(
          Stream.value(utf8.encode('%PDF-1.7 body')),
          200,
          headers: {'content-type': 'application/pdf'},
        );
      });
      final file = await downloader(
        client,
      ).download('https://a.org/b.pdf#page=4');
      expect(requested.hasFragment, isFalse);
      expect(await file.readAsString(), '%PDF-1.7 body');
    });

    test('reports web pages and non-PDF files as not a PDF', () async {
      await expectLater(
        downloader(
          streaming(utf8.encode('<html>'), {'content-type': 'text/html'}),
        ).download('https://a.org/b.pdf'),
        throwsA(
          isA<SourceDownloadException>().having(
            (e) => e.notPdf,
            'notPdf',
            isTrue,
          ),
        ),
      );
      await expectLater(
        downloader(
          streaming(utf8.encode('PK zip'), {
            'content-type': 'application/octet-stream',
          }),
        ).download('https://a.org/b.pdf'),
        throwsA(
          isA<SourceDownloadException>().having(
            (e) => e.notPdf,
            'notPdf',
            isTrue,
          ),
        ),
      );
      expect(directory.listSync(), isEmpty);
    });

    test('stops large and failed downloads', () async {
      await expectLater(
        downloader(
          streaming(List.filled(200, 37), {'content-type': 'application/pdf'}),
        ).download('https://a.org/big.pdf'),
        throwsA(
          isA<SourceDownloadException>().having(
            (e) => e.message,
            'message',
            contains('too large'),
          ),
        ),
      );
      await expectLater(
        downloader(
          streaming(const [], const {}, 404),
        ).download('https://a.org/x.pdf'),
        throwsA(
          isA<SourceDownloadException>().having(
            (e) => e.message,
            'message',
            contains('404'),
          ),
        ),
      );
      expect(directory.listSync(), isEmpty);
    });
  });
}
