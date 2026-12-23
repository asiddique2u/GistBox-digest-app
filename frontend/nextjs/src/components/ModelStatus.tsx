"use client";

import { useSyncExternalStore } from "react";
import { modelState, onModelState } from "@/lib/embedder";

/** Shown while the search model downloads into the browser (once). */
export function ModelStatus() {
  const state = useSyncExternalStore(onModelState, modelState, modelState);
  if (state.status === "loading") {
    return (
      <p className="notice-card">
        Downloading the search model into this browser ({Math.round(state.progress)}%). This
        happens once, about 135 MB; after that, PDFs are indexed and searched right here.
      </p>
    );
  }
  if (state.status === "failed") {
    return <p className="form-error">The search model could not be loaded: {state.message}</p>;
  }
  return null;
}
