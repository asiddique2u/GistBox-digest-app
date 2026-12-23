"use client";

import { LoaderCircle, Send } from "lucide-react";
import { useEffect, useRef, useState, type FormEvent } from "react";
import { ApiError, ask, wakeUp, type ChatTurn } from "@/lib/api";
import { warmUp } from "@/lib/embedder";
import { library, location, type SearchHit } from "@/lib/library";
import { Markdown } from "./Markdown";
import { Passages } from "./Passages";

type Exchange = {
  question: string;
  answer: string;
  sources: SearchHit[];
  state: "searching" | "answering" | "done" | "failed";
  error?: string;
};

const HISTORY_EXCHANGES = 2;
const MAX_HISTORY_CHARS = 1500;

function history(exchanges: Exchange[]): ChatTurn[] {
  return exchanges
    .filter((e) => e.state === "done" && e.answer)
    .slice(-HISTORY_EXCHANGES)
    .flatMap((e) => {
      // Earlier citation numbers refer to other passages.
      const answer = e.answer.replace(/\[(\d{1,2})\]/g, "").trim();
      return [
        { role: "user" as const, content: e.question },
        {
          role: "assistant" as const,
          content: answer.length <= MAX_HISTORY_CHARS ? answer : `${answer.slice(0, MAX_HISTORY_CHARS)}…`,
        },
      ];
    });
}

/** Questions and answers about a set of documents, with cited sources. */
export function ChatPanel({
  documentIds,
  placeholder = "Ask a question about your PDFs",
}: {
  documentIds: Set<string> | undefined;
  placeholder?: string;
}) {
  const [exchanges, setExchanges] = useState<Exchange[]>([]);
  const [input, setInput] = useState("");
  const [openSource, setOpenSource] = useState<{ index: number; number: number | null }>({
    index: -1,
    number: null,
  });
  const end = useRef<HTMLDivElement>(null);
  const busy = exchanges.some((e) => e.state === "searching" || e.state === "answering");

  useEffect(() => {
    wakeUp();
    void warmUp().catch(() => undefined);
  }, []);
  useEffect(() => {
    // A block body: browsers may return a Promise from scrollIntoView, and
    // React would take a returned value for a cleanup function.
    void end.current?.scrollIntoView({ block: "end", behavior: "smooth" });
  }, [exchanges]);

  async function send(question: string, earlier: Exchange[] = exchanges) {
    const exchange: Exchange = { question, answer: "", sources: [], state: "searching" };
    const update = () => setExchanges([...earlier, { ...exchange }]);
    update();
    try {
      const hits = await library.search(question, { documentIds });
      if (!hits.length) {
        exchange.state = "failed";
        exchange.error = "Nothing has been indexed yet. Wait for indexing to finish.";
        update();
        return;
      }
      exchange.sources = hits;
      exchange.state = "answering";
      update();
      const passages = hits.map((hit, i) => ({
        id: i + 1,
        document: hit.document.title,
        page: hit.chunk.p,
        text: hit.chunk.t,
      }));
      for await (const piece of ask(question, passages, history(earlier))) {
        exchange.answer += piece;
        update();
      }
      exchange.state = "done";
    } catch (error) {
      exchange.state = "failed";
      exchange.error =
        error instanceof ApiError ? error.message : "Your PDFs could not be searched. Try again.";
    }
    update();
  }

  function submit(event: FormEvent) {
    event.preventDefault();
    const question = input.trim();
    if (!question || busy) {
      return;
    }
    setInput("");
    void send(question);
  }

  return (
    <div className="chat">
      <div className="chat-log" aria-live="polite">
        {exchanges.length === 0 ? (
          <p className="muted">
            Answers come only from your documents, with numbered citations you can open.
          </p>
        ) : null}
        {exchanges.map((exchange, index) => (
          <div className="chat-exchange" key={index}>
            <p className="chat-question">{exchange.question}</p>
            <div className="chat-answer">
              {exchange.state === "searching" ? (
                <p className="muted">
                  <LoaderCircle className="spin" size={14} /> Searching your documents…
                </p>
              ) : null}
              {exchange.answer ? (
                <Markdown
                  onCite={(number) => setOpenSource({ index, number })}
                  sourceCount={exchange.sources.length}
                  text={exchange.answer}
                />
              ) : exchange.state === "answering" ? (
                <p className="muted">
                  <LoaderCircle className="spin" size={14} /> Writing the answer…
                </p>
              ) : null}
              {exchange.state === "failed" ? (
                <p className="form-error">
                  {exchange.error}{" "}
                  <button
                    className="link-button"
                    disabled={busy}
                    onClick={() =>
                      void send(
                        exchange.question,
                        exchanges.filter((e) => e !== exchange),
                      )
                    }
                    type="button"
                  >
                    Try again
                  </button>
                </p>
              ) : null}
              {exchange.state !== "searching" ? (
                <Passages
                  onToggle={(number) => setOpenSource({ index, number })}
                  open={openSource.index === index ? openSource.number : null}
                  passages={exchange.sources.map((hit) => ({
                    title: hit.document.title,
                    location: location(hit.document, hit.chunk.p),
                    text: hit.chunk.t,
                  }))}
                />
              ) : null}
            </div>
          </div>
        ))}
        <div ref={end} />
      </div>
      <form className="chat-input" onSubmit={submit}>
        <input
          aria-label="Your question"
          maxLength={1000}
          onChange={(event) => setInput(event.target.value)}
          placeholder={placeholder}
          value={input}
        />
        <button aria-label="Send" className="small-button" disabled={busy || !input.trim()} type="submit">
          <Send size={15} />
        </button>
      </form>
    </div>
  );
}
