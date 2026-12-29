"use client";

import { ExternalLink } from "lucide-react";

/** One cited source: where it is, and a link to its original page. */
export type PassageView = { title: string; location: string; href: string | null };

/**
 * The numbered sources an answer or lesson cites. Each opens its original
 * page (or web page) in a new tab; the passage text itself isn't shown.
 */
export function Passages({ passages }: { passages: PassageView[] }) {
  if (!passages.length) {
    return null;
  }
  return (
    <div className="passages">
      <p className="passages-label">Sources</p>
      <ol>
        {passages.map((passage, i) => (
          <li key={i} id={`passage-${i + 1}`}>
            {passage.href ? (
              <a
                className="passage-head"
                href={passage.href}
                rel="noopener"
                target="_blank"
                title={`Open ${passage.location.toLowerCase()} of ${passage.title} in a new tab`}
              >
                <span className="passage-number">{i + 1}</span>
                <span className="passage-title">{passage.title}</span>
                <span className="passage-location">{passage.location}</span>
                <ExternalLink aria-hidden="true" size={13} />
              </a>
            ) : (
              <span
                className="passage-head passage-head-plain"
                title="The original isn't saved in this browser"
              >
                <span className="passage-number">{i + 1}</span>
                <span className="passage-title">{passage.title}</span>
                <span className="passage-location">{passage.location}</span>
              </span>
            )}
          </li>
        ))}
      </ol>
    </div>
  );
}
