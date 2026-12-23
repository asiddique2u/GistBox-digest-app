/// Study packs: an outline of topics, the sources collected for it, and the
/// student's lessons, quiz questions and progress. All of it lives on the
/// phone.
library;

enum StudyLevel {
  school('School'),
  university('University'),
  interview('Interview'),
  general('General');

  const StudyLevel(this.label);

  final String label;

  static StudyLevel parse(Object? value) => StudyLevel.values.firstWhere(
    (level) => level.name == value,
    orElse: () => StudyLevel.general,
  );
}

class StudyTopic {
  const StudyTopic({
    required this.id,
    required this.title,
    this.summary = '',
    this.page,
    this.lastPage,
  });

  factory StudyTopic.fromJson(Map<String, Object?> json) => StudyTopic(
    id: _string(json, 'id'),
    title: _string(json, 'title'),
    summary: json['summary'] is String ? json['summary']! as String : '',
    page: json['page'] is int ? json['page']! as int : null,
    lastPage: json['lastPage'] is int ? json['lastPage']! as int : null,
  );

  final String id;
  final String title;
  final String summary;

  /// Where the topic starts in a PDF, when known.
  final int? page;

  /// Where it ends, when the PDF's own contents say so; lessons and quizzes
  /// then use only these pages.
  final int? lastPage;

  /// "p. 12" or "pp. 12–30", or null when the page is not known.
  String? get pages {
    final first = page;
    if (first == null) {
      return null;
    }
    final last = lastPage;
    return last == null || last <= first ? 'p. $first' : 'pp. $first–$last';
  }

  /// What the phone searches for to find this topic's passages.
  String get searchText => summary.isEmpty ? title : '$title. $summary';

  Map<String, Object?> toJson() => {
    'id': id,
    'title': title,
    'summary': summary,
    'page': ?page,
    'lastPage': ?lastPage,
  };
}

enum SourceKind {
  web,
  pdf,

  /// A file the student added from their phone.
  upload,

  /// A PDF from the Ask library. The pack only links to it: removing the
  /// pack leaves the PDF in Ask.
  library,
}

enum SourceStatus {
  /// Found by research; not chosen yet, or waiting to be collected.
  pending,
  collecting,
  added,
  failed,

  /// The student unticked it.
  skipped,
}

class PackSource {
  PackSource({
    required this.title,
    required this.kind,
    this.url,
    this.reason = '',
    this.topicIds = const [],
    this.status = SourceStatus.pending,
    this.documentId,
    this.error,
  });

  factory PackSource.fromJson(Map<String, Object?> json) {
    final status = SourceStatus.values.firstWhere(
      (s) => s.name == json['status'],
      orElse: () => SourceStatus.pending,
    );
    return PackSource(
      title: _string(json, 'title'),
      kind: SourceKind.values.firstWhere(
        (k) => k.name == json['kind'],
        orElse: () => SourceKind.web,
      ),
      url: json['url'] as String?,
      reason: json['reason'] is String ? json['reason']! as String : '',
      topicIds: _strings(json['topicIds']),
      // Collection stopped when the app closed; it is picked up again.
      status: status == SourceStatus.collecting ? SourceStatus.pending : status,
      documentId: json['documentId'] as String?,
      error: json['error'] as String?,
    );
  }

  final String title;
  final SourceKind kind;
  final String? url;
  final String reason;
  final List<String> topicIds;
  SourceStatus status;
  String? documentId;
  String? error;

  String get host {
    final uri = url == null ? null : Uri.tryParse(url!);
    final host = uri?.host ?? '';
    return host.startsWith('www.') ? host.substring(4) : host;
  }

  Map<String, Object?> toJson() => {
    'title': title,
    'kind': kind.name,
    'url': ?url,
    'reason': reason,
    'topicIds': topicIds,
    'status': status.name,
    'documentId': ?documentId,
    'error': ?error,
  };
}

/// A passage shown with a lesson or a question, kept so it can be read
/// offline even after the search index changes.
class SavedPassage {
  const SavedPassage({
    required this.documentId,
    required this.documentTitle,
    required this.location,
    required this.page,
    required this.text,
  });

  factory SavedPassage.fromJson(Map<String, Object?> json) => SavedPassage(
    documentId: _string(json, 'documentId'),
    documentTitle: _string(json, 'documentTitle'),
    location: _string(json, 'location'),
    page: json['page'] is int ? json['page']! as int : 1,
    text: _string(json, 'text'),
  );

  final String documentId;
  final String documentTitle;

  /// "Page 4" or "Section 4".
  final String location;
  final int page;
  final String text;

  Map<String, Object?> toJson() => {
    'documentId': documentId,
    'documentTitle': documentTitle,
    'location': location,
    'page': page,
    'text': text,
  };
}

class SavedLesson {
  const SavedLesson({
    required this.markdown,
    required this.sources,
    required this.createdAt,
  });

  factory SavedLesson.fromJson(Map<String, Object?> json) => SavedLesson(
    markdown: _string(json, 'markdown'),
    sources: [
      for (final source in _maps(json['sources']))
        SavedPassage.fromJson(source),
    ],
    createdAt: _date(json, 'createdAt'),
  );

  final String markdown;

  /// Numbered as the lesson cites them: sources[0] is [1].
  final List<SavedPassage> sources;
  final DateTime createdAt;

  Map<String, Object?> toJson() => {
    'markdown': markdown,
    'sources': [for (final source in sources) source.toJson()],
    'createdAt': createdAt.toUtc().toIso8601String(),
  };
}

class QuizItem {
  QuizItem({
    required this.id,
    required this.topicId,
    required this.question,
    required this.options,
    required this.answer,
    required this.explanation,
    required this.passage,
    this.timesAsked = 0,
    this.timesWrong = 0,
    this.reported = false,
  });

  factory QuizItem.fromJson(Map<String, Object?> json) {
    final options = _strings(json['options']);
    final answer = json['answer'];
    if (options.length != 4 || answer is! int || answer < 0 || answer > 3) {
      throw const FormatException('A saved question is not valid.');
    }
    return QuizItem(
      id: _string(json, 'id'),
      topicId: _string(json, 'topicId'),
      question: _string(json, 'question'),
      options: options,
      answer: answer,
      explanation: _string(json, 'explanation'),
      passage: SavedPassage.fromJson(
        json['passage'] is Map<String, Object?>
            ? json['passage']! as Map<String, Object?>
            : const {},
      ),
      timesAsked: json['timesAsked'] is int ? json['timesAsked']! as int : 0,
      timesWrong: json['timesWrong'] is int ? json['timesWrong']! as int : 0,
      reported: json['reported'] == true,
    );
  }

  final String id;
  final String topicId;
  final String question;
  final List<String> options;

  /// The index of the correct option.
  final int answer;
  final String explanation;
  final SavedPassage passage;
  int timesAsked;
  int timesWrong;

  /// The student said the question is wrong; it is never asked again.
  bool reported;

  Map<String, Object?> toJson() => {
    'id': id,
    'topicId': topicId,
    'question': question,
    'options': options,
    'answer': answer,
    'explanation': explanation,
    'passage': passage.toJson(),
    'timesAsked': timesAsked,
    'timesWrong': timesWrong,
    if (reported) 'reported': true,
  };
}

/// How a topic is going, and when it should be quizzed again.
///
/// A topic enters the review schedule when a quiz on it scores below
/// [passMark]. It is then due after 1 day; each passed review moves it to
/// the next interval (3, then 7 days), a failed one starts again at 1 day,
/// and passing the 7-day review takes it off the schedule.
class TopicProgress {
  TopicProgress({
    this.studied = false,
    this.quizzes = 0,
    this.lastScore,
    this.reviewStage,
    this.reviewDue,
  });

  factory TopicProgress.fromJson(Map<String, Object?> json) => TopicProgress(
    studied: json['studied'] == true,
    quizzes: json['quizzes'] is int ? json['quizzes']! as int : 0,
    lastScore: (json['lastScore'] as num?)?.toDouble(),
    reviewStage: json['reviewStage'] as int?,
    reviewDue: json['reviewDue'] is String
        ? DateTime.tryParse(json['reviewDue']! as String)
        : null,
  );

  static const passMark = 0.8;
  static const reviewIntervals = [
    Duration(days: 1),
    Duration(days: 3),
    Duration(days: 7),
  ];

  bool studied;
  int quizzes;

  /// The share of answers right in the last quiz, from 0 to 1.
  double? lastScore;

  /// The index into [reviewIntervals] of the next review, or null when the
  /// topic is not on the review schedule.
  int? reviewStage;
  DateTime? reviewDue;

  bool isDue(DateTime now) => reviewDue != null && !reviewDue!.isAfter(now);

  /// Records a finished quiz and moves the review schedule on.
  void recordQuiz({
    required int correct,
    required int total,
    required DateTime now,
  }) {
    if (total <= 0) {
      return;
    }
    final score = correct / total;
    quizzes++;
    lastScore = score;
    if (score < passMark) {
      reviewStage = 0;
      reviewDue = now.add(reviewIntervals[0]);
      return;
    }
    studied = true;
    final stage = reviewStage;
    if (stage == null) {
      return;
    }
    final next = stage + 1;
    if (next < reviewIntervals.length) {
      reviewStage = next;
      reviewDue = now.add(reviewIntervals[next]);
    } else {
      reviewStage = null;
      reviewDue = null;
    }
  }

  Map<String, Object?> toJson() => {
    if (studied) 'studied': true,
    'quizzes': quizzes,
    'lastScore': ?lastScore,
    'reviewStage': ?reviewStage,
    'reviewDue': ?reviewDue?.toUtc().toIso8601String(),
  };
}

enum PackStatus {
  /// Research found sources; the student has not chosen yet.
  choosingSources,
  ready,
}

class StudyPack {
  StudyPack({
    required this.id,
    required this.topic,
    required this.level,
    required this.createdAt,
    required this.outline,
    required this.sources,
    this.status = PackStatus.ready,
    this.notice,
    Map<String, SavedLesson>? lessons,
    List<QuizItem>? questions,
    Map<String, TopicProgress>? progress,
  }) : lessons = lessons ?? {},
       questions = questions ?? [],
       progress = progress ?? {};

  factory StudyPack.fromJson(Map<String, Object?> json) {
    final lessons = json['lessons'];
    final progress = json['progress'];
    return StudyPack(
      id: _string(json, 'id'),
      topic: _string(json, 'topic'),
      level: StudyLevel.parse(json['level']),
      createdAt: _date(json, 'createdAt'),
      status: json['status'] == PackStatus.choosingSources.name
          ? PackStatus.choosingSources
          : PackStatus.ready,
      notice: json['notice'] is String ? json['notice']! as String : null,
      outline: [for (final t in _maps(json['outline'])) StudyTopic.fromJson(t)],
      sources: [for (final s in _maps(json['sources'])) PackSource.fromJson(s)],
      lessons: {
        if (lessons is Map<String, Object?>)
          for (final entry in lessons.entries)
            if (entry.value is Map<String, Object?>)
              entry.key: SavedLesson.fromJson(
                entry.value! as Map<String, Object?>,
              ),
      },
      questions: [
        for (final q in _maps(json['questions'])) QuizItem.fromJson(q),
      ],
      progress: {
        if (progress is Map<String, Object?>)
          for (final entry in progress.entries)
            if (entry.value is Map<String, Object?>)
              entry.key: TopicProgress.fromJson(
                entry.value! as Map<String, Object?>,
              ),
      },
    );
  }

  final String id;
  final String topic;
  final StudyLevel level;
  final DateTime createdAt;
  final List<StudyTopic> outline;
  final List<PackSource> sources;
  PackStatus status;

  /// Why the sources may be weaker than usual, such as when the web search
  /// limit was used up and an AI model suggested them without searching.
  final String? notice;
  final Map<String, SavedLesson> lessons;
  final List<QuizItem> questions;
  final Map<String, TopicProgress> progress;

  TopicProgress progressOf(String topicId) =>
      progress.putIfAbsent(topicId, TopicProgress.new);

  StudyTopic? topicById(String id) {
    for (final topic in outline) {
      if (topic.id == id) {
        return topic;
      }
    }
    return null;
  }

  /// The Ask PDF this pack is the contents of, or null for a study pack.
  String? get libraryDocumentId {
    for (final source in sources) {
      if (source.kind == SourceKind.library) {
        return source.documentId;
      }
    }
    return null;
  }

  /// The topic a "Quiz me" should test: a review that is due, then a topic
  /// never quizzed (in order), then the weakest one.
  StudyTopic? nextQuizTopic(DateTime now) {
    final due = dueTopics(now);
    if (due.isNotEmpty) {
      return due.first;
    }
    for (final topic in outline) {
      if ((progress[topic.id]?.quizzes ?? 0) == 0) {
        return topic;
      }
    }
    StudyTopic? weakest;
    var lowest = 2.0;
    for (final topic in outline) {
      final score = progress[topic.id]?.lastScore ?? 0;
      if (score < lowest) {
        lowest = score;
        weakest = topic;
      }
    }
    return weakest;
  }

  Set<String> get documentIds => {
    for (final source in sources)
      if (source.status == SourceStatus.added && source.documentId != null)
        source.documentId!,
  };

  List<StudyTopic> dueTopics(DateTime now) => [
    for (final topic in outline)
      if (progress[topic.id]?.isDue(now) ?? false) topic,
  ];

  int get studiedCount =>
      outline.where((t) => progress[t.id]?.studied ?? false).length;

  List<QuizItem> questionsFor(String topicId) => [
    for (final question in questions)
      if (question.topicId == topicId && !question.reported) question,
  ];

  Map<String, Object?> toJson() => {
    'id': id,
    'topic': topic,
    'level': level.name,
    'createdAt': createdAt.toUtc().toIso8601String(),
    'status': status.name,
    'notice': ?notice,
    'outline': [for (final topic in outline) topic.toJson()],
    'sources': [for (final source in sources) source.toJson()],
    'lessons': {
      for (final entry in lessons.entries) entry.key: entry.value.toJson(),
    },
    'questions': [for (final question in questions) question.toJson()],
    'progress': {
      for (final entry in progress.entries) entry.key: entry.value.toJson(),
    },
  };
}

String _string(Map<String, Object?> json, String key) {
  final value = json[key];
  if (value is! String) {
    throw FormatException('A saved study pack is missing "$key".');
  }
  return value;
}

DateTime _date(Map<String, Object?> json, String key) {
  final value = DateTime.tryParse(_string(json, key));
  if (value == null) {
    throw FormatException('A saved study pack has a bad "$key".');
  }
  return value;
}

List<String> _strings(Object? value) => [
  if (value is List<Object?>)
    for (final item in value)
      if (item is String) item,
];

List<Map<String, Object?>> _maps(Object? value) => [
  if (value is List<Object?>)
    for (final item in value)
      if (item is Map<String, Object?>) item,
];
