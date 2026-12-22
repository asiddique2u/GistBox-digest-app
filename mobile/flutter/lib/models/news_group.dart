import 'package:gistbox_mobile/models/digest_record.dart';

const maxGroupSources = 10;
const maxGroupNameLength = 40;

class NewsGroup {
  NewsGroup({
    required this.id,
    required this.name,
    required List<String> urls,
    this.detailLevel = DigestDetailLevel.short,
  }) : urls = List.unmodifiable(urls);

  factory NewsGroup.fromJson(Map<String, Object?> json) {
    final id = json['id'];
    final name = json['name'];
    final urls = json['urls'];
    final detailLevel = DigestDetailLevel.values.where(
      (level) => level.wireValue == json['detail_level'],
    );
    if (id is! String ||
        id.isEmpty ||
        name is! String ||
        name.trim().isEmpty ||
        urls is! List<Object?> ||
        urls.any((url) => url is! String || url.isEmpty) ||
        detailLevel.isEmpty) {
      throw const FormatException('A saved news group is not valid.');
    }
    return NewsGroup(
      id: id,
      name: name,
      urls: urls.cast<String>(),
      detailLevel: detailLevel.first,
    );
  }

  final String id;
  final String name;
  final List<String> urls;
  final DigestDetailLevel detailLevel;

  Map<String, Object?> toJson() => {
    'id': id,
    'name': name,
    'urls': urls,
    'detail_level': detailLevel.wireValue,
  };
}

/// Returns a complete link, adding https:// when the user left it out, or null
/// when [input] is not a web address.
String? normalizeSourceUrl(String input) {
  final text = input.trim();
  if (text.isEmpty || text.contains(RegExp(r'\s'))) {
    return null;
  }
  final uri = Uri.tryParse(text.contains('://') ? text : 'https://$text');
  if (uri == null ||
      (uri.scheme != 'http' && uri.scheme != 'https') ||
      uri.userInfo.isNotEmpty ||
      !RegExp(r'[^.]\.[^.]').hasMatch(uri.host)) {
    return null;
  }
  final withPath = uri.path.isEmpty ? uri.replace(path: '/') : uri;
  return withPath.removeFragment().toString();
}

/// A short name for a source, such as "thehindu.com".
String sourceLabel(String url) {
  final uri = Uri.parse(url);
  final host = uri.host.startsWith('www.') ? uri.host.substring(4) : uri.host;
  return uri.path.length > 1 ? '$host${uri.path}' : host;
}

/// Suggestions for new users. Each source was checked against the backend.
const starterGroups = <({String name, List<String> urls})>[
  (
    name: 'Indian news',
    urls: [
      'https://www.thehindu.com/',
      'https://indianexpress.com/',
      'https://www.ndtv.com/',
      'https://www.hindustantimes.com/',
    ],
  ),
  (
    name: 'Arab news',
    urls: [
      'https://www.aljazeera.com/',
      'https://www.arabnews.com/',
      'https://gulfnews.com/',
      'https://www.khaleejtimes.com/',
    ],
  ),
];
