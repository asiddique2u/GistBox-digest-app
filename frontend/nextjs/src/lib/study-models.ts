/**
 * Study packs, in the same JSON shape the phone saves (study_models.dart),
 * so Google Drive sync can move them between phone and website.
 */
import type { StudyLevel } from "./api";

export type StudyTopic = {
  id: string;
  title: string;
  summary: string;
  page?: number;
  lastPage?: number;
};

export type SourceKind = "web" | "pdf" | "upload" | "library";
export type SourceStatus = "pending" | "collecting" | "added" | "failed" | "skipped";

export type PackSource = {
  title: string;
  kind: SourceKind;
  url?: string;
  reason: string;
  topicIds: string[];
  status: SourceStatus;
  documentId?: string;
  error?: string;
};

export type SavedPassage = {
  documentId: string;
  documentTitle: string;
  location: string;
  page: number;
  text: string;
};

export type SavedLesson = { markdown: string; sources: SavedPassage[]; createdAt: string };

export type QuizItem = {
  id: string;
  topicId: string;
  question: string;
  options: string[];
  answer: number;
  explanation: string;
  passage: SavedPassage;
  timesAsked: number;
  timesWrong: number;
  reported?: boolean;
};

export type TopicProgress = {
  studied?: boolean;
  quizzes: number;
  lastScore?: number;
  reviewStage?: number;
  reviewDue?: string;
};

export type StudyPack = {
  id: string;
  topic: string;
  level: StudyLevel;
  createdAt: string;
  status: "choosingSources" | "ready";
  notice?: string;
  outline: StudyTopic[];
  sources: PackSource[];
  lessons: Record<string, SavedLesson>;
  questions: QuizItem[];
  progress: Record<string, TopicProgress>;
};

export const LEVELS: { value: StudyLevel; label: string }[] = [
  { value: "school", label: "School" },
  { value: "university", label: "University" },
  { value: "interview", label: "Interview" },
  { value: "general", label: "General" },
];

export function levelLabel(level: StudyLevel): string {
  return LEVELS.find((l) => l.value === level)?.label ?? "General";
}

export const PASS_MARK = 0.8;
const REVIEW_DAYS = [1, 3, 7];
const DAY = 24 * 60 * 60 * 1000;

export function pagesLabel(topic: StudyTopic): string | null {
  if (topic.page === undefined) {
    return null;
  }
  return topic.lastPage === undefined || topic.lastPage <= topic.page
    ? `p. ${topic.page}`
    : `pp. ${topic.page}–${topic.lastPage}`;
}

export function searchText(topic: StudyTopic): string {
  return topic.summary ? `${topic.title}. ${topic.summary}` : topic.title;
}

export function isDue(progress: TopicProgress | undefined, now: Date): boolean {
  return !!progress?.reviewDue && new Date(progress.reviewDue) <= now;
}

/** Records a finished quiz and moves the 1, 3, 7-day review schedule on. */
export function recordQuiz(progress: TopicProgress, correct: number, total: number, now: Date) {
  if (total <= 0) {
    return;
  }
  const score = correct / total;
  progress.quizzes = (progress.quizzes ?? 0) + 1;
  progress.lastScore = score;
  if (score < PASS_MARK) {
    progress.reviewStage = 0;
    progress.reviewDue = new Date(now.getTime() + REVIEW_DAYS[0] * DAY).toISOString();
    return;
  }
  progress.studied = true;
  if (progress.reviewStage === undefined) {
    return;
  }
  const next = progress.reviewStage + 1;
  if (next < REVIEW_DAYS.length) {
    progress.reviewStage = next;
    progress.reviewDue = new Date(now.getTime() + REVIEW_DAYS[next] * DAY).toISOString();
  } else {
    delete progress.reviewStage;
    delete progress.reviewDue;
  }
}

export function progressOf(pack: StudyPack, topicId: string): TopicProgress {
  pack.progress[topicId] ??= { quizzes: 0 };
  return pack.progress[topicId];
}

export function documentIds(pack: StudyPack): Set<string> {
  return new Set(
    pack.sources
      .filter((s) => s.status === "added" && s.documentId)
      .map((s) => s.documentId as string),
  );
}

export function libraryDocumentId(pack: StudyPack): string | undefined {
  return pack.sources.find((s) => s.kind === "library")?.documentId;
}

export function dueTopics(pack: StudyPack, now: Date): StudyTopic[] {
  return pack.outline.filter((t) => isDue(pack.progress[t.id], now));
}

/** A due review first, then a topic never quizzed, then the weakest one. */
export function nextQuizTopic(pack: StudyPack, now: Date): StudyTopic | undefined {
  const due = dueTopics(pack, now);
  if (due.length) {
    return due[0];
  }
  const fresh = pack.outline.find((t) => (pack.progress[t.id]?.quizzes ?? 0) === 0);
  if (fresh) {
    return fresh;
  }
  let weakest: StudyTopic | undefined;
  let lowest = 2;
  for (const topic of pack.outline) {
    const score = pack.progress[topic.id]?.lastScore ?? 0;
    if (score < lowest) {
      lowest = score;
      weakest = topic;
    }
  }
  return weakest;
}

export function questionsFor(pack: StudyPack, topicId: string): QuizItem[] {
  return pack.questions.filter((q) => q.topicId === topicId && !q.reported);
}

export function studiedCount(pack: StudyPack): number {
  return pack.outline.filter((t) => pack.progress[t.id]?.studied).length;
}

/** Fills in fields an older or partial saved pack may lack. */
export function normalisePack(raw: StudyPack): StudyPack {
  return {
    ...raw,
    status: raw.status === "choosingSources" ? "choosingSources" : "ready",
    outline: raw.outline ?? [],
    sources: (raw.sources ?? []).map((s) => ({
      ...s,
      reason: s.reason ?? "",
      topicIds: s.topicIds ?? [],
      // Collection stopped when the page closed; it is picked up again.
      status: s.status === "collecting" ? "pending" : (s.status ?? "pending"),
    })),
    lessons: raw.lessons ?? {},
    questions: raw.questions ?? [],
    progress: raw.progress ?? {},
  };
}
