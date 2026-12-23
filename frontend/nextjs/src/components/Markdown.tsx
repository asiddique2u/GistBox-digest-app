"use client";

import ReactMarkdown from "react-markdown";
import remarkGfm from "remark-gfm";

/** Turns "[2]" citations of known sources into links to those sources. */
function linkCitations(markdown: string, count: number): string {
  return markdown.replace(/\[(\d{1,2})\](?!\()/g, (match, digits: string) => {
    const number = Number(digits);
    return number >= 1 && number <= count ? `[\\[${number}\\]](#cite-${number})` : match;
  });
}

export function Markdown({
  text,
  sourceCount = 0,
  onCite,
}: {
  text: string;
  sourceCount?: number;
  onCite?: (number: number) => void;
}) {
  return (
    <div className="markdown-content">
      <ReactMarkdown
        components={{
          a: ({ href, children }) => {
            const cite = href?.match(/^#cite-(\d+)$/);
            if (cite) {
              return (
                <button
                  className="cite-button"
                  onClick={() => onCite?.(Number(cite[1]))}
                  type="button"
                >
                  {children}
                </button>
              );
            }
            return (
              <a href={href} rel="noreferrer" target="_blank">
                {children}
              </a>
            );
          },
        }}
        remarkPlugins={[remarkGfm]}
      >
        {linkCitations(text, sourceCount)}
      </ReactMarkdown>
    </div>
  );
}
