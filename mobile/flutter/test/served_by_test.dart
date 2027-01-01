import 'package:flutter_test/flutter_test.dart';
import 'package:gistbox_mobile/data/backend_hosts.dart';
import 'package:gistbox_mobile/data/served_by.dart';
import 'package:gistbox_mobile/widgets/service_quality_bar.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';

Map<String, String> served(String provider, String quality) => {
  providerHeader: provider,
  qualityHeader: quality,
};

void main() {
  test('the first answer sets the label without a notice', () {
    final tracker = ServedByTracker()..note(served('gemini', 'medium'));
    expect(tracker.current, const ServedBy('gemini', ServiceQuality.medium));
    expect(tracker.takeNotice(), isNull);
  });

  test('warns when answers move to a lower-quality service', () {
    final tracker = ServedByTracker()
      ..note(served('gemini', 'medium'))
      ..note(served('openrouter', 'low'));
    final notice = tracker.takeNotice()!;
    expect(notice.warning, isTrue);
    expect(notice.message, contains('OpenRouter (low quality)'));
    expect(notice.message, contains('Google Gemini is busy'));
    expect(tracker.takeNotice(), isNull);
  });

  test('tells when answers move back up', () {
    final tracker = ServedByTracker()
      ..note(served('openrouter', 'low'))
      ..note(served('gemini', 'medium'));
    final notice = tracker.takeNotice()!;
    expect(notice.warning, isFalse);
    expect(
      notice.message,
      'Answers now come from Google Gemini (medium quality) again.',
    );
  });

  test('ignores replies without the headers or with unknown quality', () {
    final tracker = ServedByTracker()
      ..note(served('gemini', 'medium'))
      ..note(const {})
      ..note(served('openrouter', 'great'));
    expect(tracker.current?.provider, 'gemini');
    expect(tracker.takeNotice(), isNull);
  });

  test('the host client reports the service of a successful reply', () async {
    final before = servedByTracker.current;
    final client = MockClient(
      (request) async => http.Response(
        '{}',
        200,
        headers: {
          'content-type': 'application/json',
          ...served('openai', 'high'),
        },
      ),
    );
    await BackendHosts.parse('https://a.example').send(
      client,
      '/research',
      (url) => http.Request('POST', url),
      timeout: const Duration(seconds: 5),
    );
    expect(
      servedByTracker.current,
      const ServedBy('openai', ServiceQuality.high),
    );
    expect(before, isNot(servedByTracker.current));
    servedByTracker.takeNotice();
  });

  testWidgets('shows the label and a snackbar when the service drops', (
    tester,
  ) async {
    final tracker = ServedByTracker();
    final key = GlobalKey<ScaffoldMessengerState>();
    await tester.pumpWidget(
      MaterialApp(
        scaffoldMessengerKey: key,
        builder: (context, child) => ServiceQualityFrame(
          tracker: tracker,
          messengerKey: key,
          child: child!,
        ),
        home: const Scaffold(body: Text('screen')),
      ),
    );
    expect(find.text('Quality: –'), findsOneWidget);

    tracker.note(served('gemini', 'medium'));
    await tester.pump();
    expect(find.text('Quality: Medium · Google Gemini'), findsOneWidget);
    expect(find.byType(SnackBar), findsNothing);

    tracker.note(served('openrouter', 'low'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('Quality: Low · OpenRouter'), findsOneWidget);
    expect(
      find.textContaining('Answers now come from OpenRouter'),
      findsOneWidget,
    );
  });
}
