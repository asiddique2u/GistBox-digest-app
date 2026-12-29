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
  citeHref,
}: {
  text: string;
  sourceCount?: number;
  /** The original page a citation number links to, opened in a new tab. */
  citeHref?: (number: number) => string | null;
}) {
  return (
    <div className="markdown-content">
      <ReactMarkdown
        components={{
          a: ({ href, children }) => {
            const cite = href?.match(/^#cite-(\d+)$/);
            if (cite) {
              const target = citeHref?.(Number(cite[1]));
              return target ? (
                <a className="cite-button" href={target} rel="noopener" target="_blank">
                  {children}
                </a>
              ) : (
                <span className="cite-button">{children}</span>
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
