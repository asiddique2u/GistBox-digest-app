import 'package:flutter_test/flutter_test.dart';
import 'package:gistbox_mobile/models/news_group.dart';

void main() {
  test('completes and tidies source links', () {
    expect(
      normalizeSourceUrl(' www.thehindu.com '),
      'https://www.thehindu.com/',
    );
    expect(normalizeSourceUrl('HTTPS://NDTV.com'), 'https://ndtv.com/');
    expect(
      normalizeSourceUrl('http://example.com/news?page=1#top'),
      'http://example.com/news?page=1',
    );
  });

  test('rejects text that is not a web address', () {
    for (final input in [
      '',
      'news',
      'two words.com',
      'ftp://example.com',
      'https://user:secret@example.com',
      'https://',
    ]) {
      expect(normalizeSourceUrl(input), isNull, reason: input);
    }
  });

  test('labels a source by its site and section', () {
    expect(sourceLabel('https://www.thehindu.com/'), 'thehindu.com');
    expect(sourceLabel('https://ndtv.com/india'), 'ndtv.com/india');
  });

  test('starter groups use complete links within the limit', () {
    for (final group in starterGroups) {
      expect(group.urls.length, lessThanOrEqualTo(maxGroupSources));
      for (final url in group.urls) {
        expect(normalizeSourceUrl(url), url);
      }
    }
  });
}
