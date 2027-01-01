import 'package:flutter/foundation.dart';

/// Which AI service answered the last GistBox request, from the headers the
/// server adds, and a notice when that changes.

enum ServiceQuality { low, medium, high }

const providerHeader = 'x-gistbox-provider';
const qualityHeader = 'x-gistbox-quality';

const _names = {
  'openai': 'OpenAI',
  'anthropic': 'Claude',
  'gemini': 'Google Gemini',
  'openrouter': 'OpenRouter',
  'ollama': 'Ollama',
  'extractive': 'no AI',
};

String providerName(String provider) => _names[provider] ?? provider;

String qualityLabel(ServiceQuality quality) => switch (quality) {
  ServiceQuality.high => 'High',
  ServiceQuality.medium => 'Medium',
  ServiceQuality.low => 'Low',
};

ServiceQuality? _parseQuality(String? value) => switch (value) {
  'high' => ServiceQuality.high,
  'medium' => ServiceQuality.medium,
  'low' => ServiceQuality.low,
  _ => null,
};

@immutable
class ServedBy {
  const ServedBy(this.provider, this.quality);

  final String provider;
  final ServiceQuality quality;

  @override
  bool operator ==(Object other) =>
      other is ServedBy &&
      other.provider == provider &&
      other.quality == quality;

  @override
  int get hashCode => Object.hash(provider, quality);
}

@immutable
class ServiceNotice {
  const ServiceNotice(this.message, {required this.warning});

  final String message;
  final bool warning;
}

/// The notice to show when the service changes from [before] to [after].
ServiceNotice? switchNotice(ServedBy? before, ServedBy after) {
  if (before == null || before.provider == after.provider) {
    return null;
  }
  final to =
      '${providerName(after.provider)} '
      '(${qualityLabel(after.quality).toLowerCase()} quality)';
  final from = providerName(before.provider);
  if (after.quality.index < before.quality.index) {
    return ServiceNotice(
      after.provider == 'extractive'
          ? 'No AI service could answer, so GistBox picked sentences from '
                'the source instead. $from may be busy or at its daily limit.'
          : 'Answers now come from $to, because $from is busy or at its '
                'daily limit. Answers may be less thorough.',
      warning: true,
    );
  }
  final again = after.quality.index > before.quality.index ? ' again' : '';
  return ServiceNotice('Answers now come from $to$again.', warning: false);
}

class ServedByTracker extends ChangeNotifier {
  ServedBy? _current;
  ServiceNotice? _notice;

  ServedBy? get current => _current;

  /// The latest switch notice, until [takeNotice] collects it.
  ServiceNotice? get notice => _notice;

  /// Reads the headers of a successful GistBox reply. Replies without them
  /// (no AI was used) change nothing.
  void note(Map<String, String> headers) {
    final provider = headers[providerHeader];
    final quality = _parseQuality(headers[qualityHeader]);
    if (provider == null || provider.isEmpty || quality == null) {
      return;
    }
    final after = ServedBy(provider, quality);
    if (after == _current) {
      return;
    }
    _notice = switchNotice(_current, after) ?? _notice;
    _current = after;
    notifyListeners();
  }

  ServiceNotice? takeNotice() {
    final notice = _notice;
    _notice = null;
    return notice;
  }
}

/// The one tracker the whole app shares.
final servedByTracker = ServedByTracker();
