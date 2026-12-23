/** Talks to the search model's background thread. */

export const DIMENSIONS = 384;
// The same id the phone saves with its vectors.
export const MODEL_ID = "multilingual-e5-small-q8@761b726";

type Listener = (state: ModelState) => void;
export type ModelState =
  | { status: "idle" }
  | { status: "loading"; progress: number }
  | { status: "ready" }
  | { status: "failed"; message: string };

let worker: Worker | null = null;
let nextId = 1;
const pending = new Map<number, { resolve: (v: Float32Array) => void; reject: (e: Error) => void }>();
const listeners = new Set<Listener>();
let state: ModelState = { status: "idle" };
const fileProgress = new Map<string, number>();

function setState(next: ModelState) {
  state = next;
  listeners.forEach((listener) => listener(state));
}

export function modelState(): ModelState {
  return state;
}

export function onModelState(listener: Listener): () => void {
  listeners.add(listener);
  return () => listeners.delete(listener);
}

function getWorker(): Worker {
  if (worker) {
    return worker;
  }
  worker = new Worker(new URL("./embed.worker.ts", import.meta.url), { type: "module" });
  worker.onmessage = (event) => {
    const data = event.data;
    if (data.type === "progress") {
      fileProgress.set(data.file ?? "", data.progress);
      const values = [...fileProgress.values()];
      setState({
        status: "loading",
        progress: values.reduce((a, b) => a + b, 0) / Math.max(1, values.length),
      });
    } else if (data.type === "ready") {
      setState({ status: "ready" });
    } else if (data.type === "result") {
      pending.get(data.id)?.resolve(data.vectors);
      pending.delete(data.id);
    } else if (data.type === "error") {
      if (state.status !== "ready") {
        setState({ status: "failed", message: data.message });
      }
      pending.get(data.id)?.reject(new Error(data.message));
      pending.delete(data.id);
    }
  };
  return worker;
}

function send(message: { texts?: string[]; warm?: boolean }): Promise<Float32Array> {
  if (state.status === "idle" || state.status === "failed") {
    setState({ status: "loading", progress: 0 });
  }
  const id = nextId++;
  return new Promise((resolve, reject) => {
    pending.set(id, { resolve, reject });
    getWorker().postMessage({ id, ...message });
  });
}

/** Loads the model ahead of the first search: about 135 MB, once. */
export function warmUp(): Promise<void> {
  return send({ warm: true }).then(() => undefined);
}

export function embedPassages(texts: string[]): Promise<Float32Array> {
  return send({ texts: texts.map((t) => `passage: ${t}`) });
}

export async function embedQuery(text: string): Promise<Float32Array> {
  return send({ texts: [`query: ${text}`] });
}
