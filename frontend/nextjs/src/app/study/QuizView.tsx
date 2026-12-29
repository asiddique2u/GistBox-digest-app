"use client";

import { ArrowLeft, ExternalLink, Flag, LoaderCircle, RefreshCw } from "lucide-react";
import Link from "next/link";
import { useCallback, useEffect, useState } from "react";
import { library } from "@/lib/library";
import { sourceHref } from "@/lib/sources";
import { study } from "@/lib/study";
import { PASS_MARK, questionsFor, type QuizItem, type StudyPack } from "@/lib/study-models";

const PER_QUIZ = 5;

export function QuizView({ pack, topicId }: { pack: StudyPack; topicId: string }) {
  const topic = pack.outline.find((t) => t.id === topicId);
  const [questions, setQuestions] = useState<QuizItem[] | null>(null);
  const [index, setIndex] = useState(0);
  const [chosen, setChosen] = useState<number | null>(null);
  const [correct, setCorrect] = useState(0);
  const [finished, setFinished] = useState(false);
  const generating = study.isGeneratingQuestions(pack.id, topicId);
  const error = study.quizError(pack.id, topicId);

  // Saved questions are reused for free; a new batch is written only when
  // too few are left or the student asks for one.
  const prepare = useCallback(
    async (fresh: boolean) => {
      const current = study.packById(pack.id);
      if (fresh || !current || questionsFor(current, topicId).length < PER_QUIZ) {
        await study.generateQuestions(pack.id, topicId);
      }
      return study.pickQuiz(pack.id, topicId);
    },
    [pack.id, topicId],
  );

  function begin(picked: QuizItem[]) {
    setQuestions(picked);
    setIndex(0);
    setChosen(null);
    setCorrect(0);
    setFinished(false);
  }

  async function start(fresh = false) {
    setQuestions(null);
    begin(await prepare(fresh));
  }

  useEffect(() => {
    let cancelled = false;
    void prepare(false).then((picked) => {
      if (!cancelled) {
        setQuestions(picked);
      }
    });
    return () => {
      cancelled = true;
    };
  }, [prepare]);

  if (!topic) {
    return <p className="muted page-pad">This topic is no longer in the pack.</p>;
  }
  const back = (
    <Link className="back-link" href={`/study?pack=${pack.id}`}>
      <ArrowLeft size={15} /> {pack.topic}
    </Link>
  );

  if (questions === null || generating) {
    return (
      <section className="app-page narrow">
        {back}
        <h1>Quiz: {topic.title}</h1>
        <p className="muted">
          <LoaderCircle className="spin" size={14} /> Writing questions from your sources…
        </p>
      </section>
    );
  }
  if (!questions.length) {
    return (
      <section className="app-page narrow">
        {back}
        <h1>Quiz: {topic.title}</h1>
        <p className="form-error">{error ?? "No questions could be written for this topic yet."}</p>
        <button className="small-button" onClick={() => void start(true)} type="button">
          <RefreshCw size={14} /> Try again
        </button>
      </section>
    );
  }
  if (finished) {
    const score = correct / questions.length;
    return (
      <section className="app-page narrow">
        {back}
        <h1>Quiz: {topic.title}</h1>
        <div className="card">
          <p className="score">
            {correct} of {questions.length} right
          </p>
          <p className="muted">
            {score >= PASS_MARK
              ? "Well done. This topic is marked as studied."
              : "This topic will come back for review tomorrow, then in 3 and 7 days."}
          </p>
          <div className="row-wrap">
            <button className="small-button" onClick={() => void start()} type="button">
              Quiz again
            </button>
            <button className="small-button tonal" onClick={() => void start(true)} type="button">
              <RefreshCw size={14} /> New questions
            </button>
            <Link className="quiet-button" href={`/study?pack=${pack.id}&lesson=${topicId}`}>
              Read the lesson
            </Link>
          </div>
        </div>
      </section>
    );
  }

  const item = questions[index];
  const answered = chosen !== null;

  function choose(option: number) {
    if (answered) {
      return;
    }
    const right = option === item.answer;
    setChosen(option);
    study.recordAnswer(item, right);
    if (right) {
      setCorrect((c) => c + 1);
    }
  }

  async function next() {
    if (index + 1 < questions!.length) {
      setIndex(index + 1);
      setChosen(null);
      return;
    }
    await study.finishQuiz(pack.id, topicId, correct, questions!.length);
    setFinished(true);
  }

  return (
    <section className="app-page narrow">
      {back}
      <h1>Quiz: {topic.title}</h1>
      <p className="muted small">
        Question {index + 1} of {questions.length}
      </p>
      <div className="card">
        <p className="quiz-question">{item.question}</p>
        <ol className="quiz-options">
          {item.options.map((option, i) => {
            const state = !answered
              ? ""
              : i === item.answer
                ? "quiz-option-right"
                : i === chosen
                  ? "quiz-option-wrong"
                  : "";
            return (
              <li key={i}>
                <button
                  className={`quiz-option ${state}`}
                  disabled={answered}
                  onClick={() => choose(i)}
                  type="button"
                >
                  <span className="quiz-letter">{"ABCD"[i]}</span> {option}
                </button>
              </li>
            );
          })}
        </ol>
        {answered ? (
          <div className="quiz-feedback" aria-live="polite">
            <p className={chosen === item.answer ? "right" : "wrong"}>
              {chosen === item.answer ? "Right." : `Not quite. The answer is ${"ABCD"[item.answer]}.`}
            </p>
            {item.explanation ? <p>{item.explanation}</p> : null}
            {(() => {
              const href = sourceHref(library.documentById(item.passage.documentId), item.passage.page);
              const label = `Source: ${item.passage.documentTitle}, ${item.passage.location}`;
              return href ? (
                <a className="link-button" href={href} rel="noopener" target="_blank">
                  {label} <ExternalLink aria-hidden="true" size={12} />
                </a>
              ) : (
                <p className="muted small">{label}</p>
              );
            })()}
            <div className="row-wrap">
              <button className="small-button" onClick={() => void next()} type="button">
                {index + 1 < questions.length ? "Next question" : "See my score"}
              </button>
              <button
                className="quiet-button"
                disabled={!!item.reported}
                onClick={() => void study.reportQuestion(pack.id, item)}
                type="button"
              >
                <Flag size={14} /> {item.reported ? "Reported" : "This question is wrong"}
              </button>
            </div>
          </div>
        ) : null}
      </div>
    </section>
  );
}
