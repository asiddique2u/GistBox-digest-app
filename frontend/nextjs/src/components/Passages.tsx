"use client";

export type PassageView = { title: string; location: string; text: string };

/** Numbered passages an answer or lesson cites; the open one is shown. */
export function Passages({
  passages,
  open,
  onToggle,
}: {
  passages: PassageView[];
  open: number | null;
  onToggle: (number: number | null) => void;
}) {
  if (!passages.length) {
    return null;
  }
  return (
    <div className="passages">
      <p className="passages-label">Sources</p>
      <ol>
        {passages.map((passage, i) => (
          <li key={i} id={`passage-${i + 1}`}>
            <button
              aria-expanded={open === i + 1}
              className="passage-head"
              onClick={() => onToggle(open === i + 1 ? null : i + 1)}
              type="button"
            >
              <span className="passage-number">{i + 1}</span>
              <span className="passage-title">{passage.title}</span>
              <span className="passage-location">{passage.location}</span>
            </button>
            {open === i + 1 ? <p className="passage-text">{passage.text}</p> : null}
          </li>
        ))}
      </ol>
    </div>
  );
}
