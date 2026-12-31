import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:gistbox_mobile/data/gistbox_api.dart' show serviceBusyMessage;
import 'package:gistbox_mobile/rag/chat_api.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

const _passage = ChatPassage(
  id: 1,
  document: 'Manual',
  page: 4,
  text: 'Two years.',
);

GistBoxChatApi api(MockClientStreamHandler handler) => GistBoxChatApi(
  baseUrl: 'https://api.example.com',
  client: MockClient.streaming(handler),
);

http.StreamedResponse ndjson(List<Object> events, {int status = 200}) =>
    http.StreamedResponse(
      Stream.fromIterable([
        for (final event in events) utf8.encode('${jsonEncode(event)}\n'),
      ]),
      status,
    );

void main() {
  test(
    'sends the question, passages and history, and streams the answer',
    () async {
      late Map<String, Object?> body;
      final chat = api((request, bodyStream) async {
        expect(request.url.toString(), 'https://api.example.com/chat');
        body =
            jsonDecode(await bodyStream.bytesToString())
                as Map<String, Object?>;
        return ndjson([
          {'type': 'delta', 'text': 'Two '},
          {'type': 'delta', 'text': 'years [1].'},
          {'type': 'done'},
        ]);
      });

      final pieces = await chat
          .ask(
            question: 'How long?',
            passages: const [_passage],
            history: const [
              ChatTurn(fromUser: true, content: 'Hi'),
              ChatTurn(fromUser: false, content: 'Hello'),
            ],
          )
          .toList();

      expect(pieces, ['Two ', 'years [1].']);
      expect(body['question'], 'How long?');
      expect(body['passages'], [
        {'id': 1, 'document': 'Manual', 'page': 4, 'text': 'Two years.'},
      ]);
      expect(body['history'], [
        {'role': 'user', 'content': 'Hi'},
        {'role': 'assistant', 'content': 'Hello'},
      ]);
    },
  );

  test('resends with 8 passages when an older backend refuses more', () async {
    final sent = <int>[];
    final chat = api((request, bodyStream) async {
      final body =
          jsonDecode(await bodyStream.bytesToString()) as Map<String, Object?>;
      final count = (body['passages']! as List).length;
      sent.add(count);
      if (count > legacyMaxPassages) {
        return http.StreamedResponse(
          Stream.value(utf8.encode('{"detail":"too many"}')),
          422,
        );
      }
      return ndjson([
        {'type': 'delta', 'text': 'Answer [1]'},
        {'type': 'done'},
      ]);
    });
    final passages = [
      for (var i = 1; i <= 12; i++)
        ChatPassage(id: i, document: 'Book', page: i, text: 'text $i'),
    ];

    final pieces = await chat.ask(question: 'q', passages: passages).toList();

    expect(pieces, ['Answer [1]']);
    expect(sent, [12, 8]);
  });

  test('does not resend when 8 or fewer passages are refused', () async {
    var calls = 0;
    final chat = api((_, _) async {
      calls++;
      return http.StreamedResponse(
        Stream.value(utf8.encode('{"detail":"Bad question."}')),
        422,
      );
    });

    await expectLater(
      chat.ask(question: 'q', passages: const [_passage]).toList(),
      throwsA(isA<ChatApiException>()),
    );
    expect(calls, 1);
  });

  test('reads events split across network packets', () async {
    final chat = api(
      (_, _) async => http.StreamedResponse(
        Stream.fromIterable([
          utf8.encode('{"type":"delta","te'),
          utf8.encode('xt":"مرحبا"}\n{"type":"do'),
          utf8.encode('ne"}\n'),
        ]),
        200,
      ),
    );
    expect(await chat.ask(question: 'q', passages: const [_passage]).toList(), [
      'مرحبا',
    ]);
  });

  test('raises the error event sent mid-answer', () async {
    final chat = api(
      (_, _) async => ndjson([
        {'type': 'delta', 'text': 'Partial'},
        {'type': 'error', 'detail': 'The answer was cut off. Try again.'},
      ]),
    );
    final pieces = <String>[];
    await expectLater(
      chat.ask(question: 'q', passages: const [_passage]).forEach(pieces.add),
      throwsA(isA<ChatApiException>()),
    );
    expect(pieces, ['Partial']);
  });

  test('treats a stream without a done event as cut off', () async {
    final chat = api(
      (_, _) async => ndjson([
        {'type': 'delta', 'text': 'a'},
      ]),
    );
    await expectLater(
      chat.ask(question: 'q', passages: const [_passage]).toList(),
      throwsA(
        isA<ChatApiException>().having(
          (e) => e.message,
          'message',
          contains('cut off'),
        ),
      ),
    );
  });

  test(
    'shows the backend detail for errors and a busy message for proxies',
    () async {
      final limited = api(
        (_, _) async => http.StreamedResponse(
          Stream.value(
            utf8.encode(
              '{"detail":"Too many questions. Wait a few minutes and try again."}',
            ),
          ),
          429,
        ),
      );
      await expectLater(
        limited.ask(question: 'q', passages: const []).toList(),
        throwsA(
          isA<ChatApiException>().having(
            (e) => e.message,
            'm',
            contains('Too many'),
          ),
        ),
      );

      final proxy = api(
        (_, _) async => http.StreamedResponse(
          Stream.value(utf8.encode('Bad Gateway')),
          502,
        ),
      );
      await expectLater(
        proxy.ask(question: 'q', passages: const []).toList(),
        throwsA(
          isA<ChatApiException>().having(
            (e) => e.message,
            'm',
            serviceBusyMessage,
          ),
        ),
      );
    },
  );

  test('reports an unreachable backend', () async {
    final chat = api((_, _) async => throw http.ClientException('offline'));
    await expectLater(
      chat.ask(question: 'q', passages: const []).toList(),
      throwsA(
        isA<ChatApiException>().having(
          (e) => e.message,
          'm',
          contains('reach'),
        ),
      ),
    );
    // Waking up never throws.
    await chat.wakeUp();
  });
}
