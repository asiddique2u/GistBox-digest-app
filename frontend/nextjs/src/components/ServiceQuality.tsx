"use client";

import { Info, TriangleAlert, X } from "lucide-react";
import { useEffect } from "react";
import { useObservable } from "@/lib/observable";
import { providerName, qualityLabel, servedBy } from "@/lib/servedBy";

const NOTICE_MS = 12_000;

/** The answer-quality label for the header, and a notice when the AI service changes. */
export function ServiceQuality() {
  useObservable(servedBy);
  const current = servedBy.current;
  const notice = servedBy.notice;

  useEffect(() => {
    servedBy.start();
  }, []);
  useEffect(() => {
    if (!notice) {
      return;
    }
    const timer = window.setTimeout(() => servedBy.dismiss(), NOTICE_MS);
    return () => window.clearTimeout(timer);
  }, [notice]);

  return (
    <>
      <span
        className={`quality-badge quality-${current?.quality ?? "unknown"}`}
        title={
          current
            ? `The last answer came from ${providerName(current.provider)}.`
            : "Shown after GistBox answers for the first time."
        }
      >
        Quality: {current ? qualityLabel(current.quality) : "–"}
        {current ? <span className="quality-provider"> · {providerName(current.provider)}</span> : null}
      </span>
      {notice ? (
        <div className={`service-notice service-notice-${notice.tone}`} role="status">
          {notice.tone === "warning" ? <TriangleAlert size={18} /> : <Info size={18} />}
          <p>{notice.message}</p>
          <button aria-label="Close" onClick={() => servedBy.dismiss()} type="button">
            <X size={16} />
          </button>
        </div>
      ) : null}
    </>
  );
}
