import 'package:flutter_test/flutter_test.dart';
import 'package:gistbox_mobile/data/json_digest_history_store.dart';
import 'package:gistbox_mobile/data/news_groups_controller.dart';
import 'package:gistbox_mobile/gistbox_app.dart';
import 'package:gistbox_mobile/models/digest_record.dart';
import 'package:gistbox_mobile/models/news_group.dart';
import 'package:gistbox_mobile/widgets/time_ago.dart';
import 'package:material_ui/material_ui.dart';

import 'news_group_fakes.dart';
import 'rag_fakes.dart';
import 'study_fakes.dart';

void main() {
  late FakeNewsGroupStore store;
  late PendingDigestRepository repository;

  setUp(() {
    store = FakeNewsGroupStore();
    repository = PendingDigestRepository();
  });

  Future<void> openNews(WidgetTester tester) async {
    await tester.pumpWidget(
      GistBoxApp(
        digestRepository: repository,
        historyStore: _EmptyHistoryStore(),
        newsGroups: NewsGroupsController(
          store: store,
          digestRepository: repository,
        ),
        pdfLibrary: fakeLibrary(),
        chatRepository: FakeChatRepository(),
        study: fakeStudy(),
      ),
    );
    await tester.tap(find.text('News'));
    await tester.pumpAndSettle();
  }

  Finder field(String label) => find.widgetWithText(TextField, label);

  testWidgets('creates a group, adds sources and shows its digests', (
    tester,
  ) async {
    await openNews(tester);
    await tester.tap(find.text('New group'));
    await tester.pumpAndSettle();

    await tester.enterText(field('Group name'), 'Local news');
    await tester.enterText(field('News site link'), 'www.ndtv.com');
    await tester.tap(find.byTooltip('Add source'));
    await tester.pump();
    expect(find.text('Sources (1 of 10)'), findsOneWidget);
    // A link still in the field is included when saving.
    await tester.enterText(field('News site link'), 'indianexpress.com');
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();

    expect(store.groups.single.name, 'Local news');
    expect(store.groups.single.urls, [
      'https://www.ndtv.com/',
      'https://indianexpress.com/',
    ]);

    await tester.tap(find.text('Get digest'));
    await tester.pump();
    expect(find.text('Updating… 2 left'), findsOneWidget);

    repository
      ..succeed('https://www.ndtv.com/', summary: '- Monsoon arrives early')
      ..fail('https://indianexpress.com/', 'GistBox is busy.');
    await tester.pumpAndSettle();

    expect(find.textContaining('Monsoon arrives early'), findsOneWidget);
    expect(find.text('GistBox is busy.'), findsOneWidget);

    await tester.tap(find.text('Retry'));
    await tester.pump();
    repository.succeed(
      'https://indianexpress.com/',
      summary: '- Budget passed',
    );
    await tester.pumpAndSettle();

    expect(find.textContaining('Budget passed'), findsOneWidget);
    expect(find.text('Retry'), findsNothing);
  });

  testWidgets('starts from a suggested group', (tester) async {
    await openNews(tester);
    await tester.tap(find.text('Arab news'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();

    expect(store.groups.single.urls, starterGroups[1].urls);
  });

  testWidgets('explains links that cannot be added', (tester) async {
    await openNews(tester);
    await tester.tap(find.text('New group'));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Save'));
    await tester.pump();
    expect(find.text('Name this group.'), findsOneWidget);
    expect(find.text('Add at least one source.'), findsOneWidget);

    await tester.enterText(field('News site link'), 'news');
    await tester.tap(find.byTooltip('Add source'));
    await tester.pump();
    expect(find.textContaining('Enter a complete web address'), findsOneWidget);

    await tester.enterText(
      field('News site link'),
      'ndtv.com https://ndtv.com',
    );
    await tester.tap(find.byTooltip('Add source'));
    await tester.pump();
    expect(find.text('ndtv.com is already in this group.'), findsOneWidget);

    await tester.enterText(
      field('News site link'),
      [for (var i = 0; i < 10; i++) 'site$i.com'].join(' '),
    );
    await tester.tap(find.byTooltip('Add source'));
    await tester.pump();
    expect(find.text('A group can have up to 10 sources.'), findsOneWidget);
    expect(find.text('Sources (10 of 10)'), findsOneWidget);
    expect(store.groups, isEmpty);
  });

  testWidgets('shows saved digests, renames and deletes a group', (
    tester,
  ) async {
    const url = 'https://www.ndtv.com/';
    store
      ..groups = [
        NewsGroup(id: 'a', name: 'Morning', urls: [url]),
      ]
      ..digests = {
        'a': {url: sampleDigest(url, summary: '- Saved headline')},
      };
    await openNews(tester);
    expect(find.text('1 source · Updated just now'), findsOneWidget);

    await tester.tap(find.text('Morning'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Saved headline'), findsOneWidget);
    expect(repository.requested, isEmpty);

    await tester.tap(find.byTooltip('Edit group'));
    await tester.pumpAndSettle();
    await tester.enterText(field('Group name'), 'Evening');
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(find.text('Evening'), findsOneWidget);
    expect(find.textContaining('Saved headline'), findsOneWidget);

    await tester.tap(find.byTooltip('Delete group'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Delete'));
    await tester.pumpAndSettle();
    expect(store.groups, isEmpty);
    expect(find.text('Your news, in one place'), findsOneWidget);
  });

  testWidgets('asks before discarding an unsaved group', (tester) async {
    await openNews(tester);
    await tester.tap(find.text('New group'));
    await tester.pumpAndSettle();
    await tester.enterText(field('Group name'), 'Draft');
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.text('Discard changes?'), findsOneWidget);

    await tester.tap(find.text('Discard'));
    await tester.pumpAndSettle();
    expect(find.text('Your news, in one place'), findsOneWidget);
  });

  testWidgets('offers a way out when saved groups are unreadable', (
    tester,
  ) async {
    store.failLoading = true;
    await openNews(tester);
    expect(find.text('Could not load your news groups'), findsOneWidget);

    await tester.tap(find.text('Start again'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Remove groups'));
    await tester.pumpAndSettle();
    expect(find.text('New group'), findsOneWidget);
  });

  test('describes how old a digest is', () {
    final now = DateTime(2026, 12, 20, 12);
    String ago(Duration age) => timeAgo(now.subtract(age), now: now);

    expect(ago(const Duration(seconds: 20)), 'just now');
    expect(ago(const Duration(minutes: 5)), '5m ago');
    expect(ago(const Duration(hours: 3)), '3h ago');
    expect(ago(const Duration(days: 2)), '2d ago');
  });
}

class _EmptyHistoryStore implements DigestHistoryStore {
  @override
  Future<List<DigestRecord>> load() async => [];

  @override
  Future<void> save(DigestRecord record) async {}

  @override
  Future<void> clear() async {}
}
