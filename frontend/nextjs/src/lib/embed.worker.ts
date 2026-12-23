/// <reference lib="webworker" />
/**
 * Runs multilingual-e5-small in a background thread. The same model file,
 * prefixes ("query: ", "passage: "), 256-token limit and mean pooling as the
 * phone, so vectors made here and on the phone can be compared.
 */
import { AutoModel, AutoTokenizer, env } from "@huggingface/transformers";

const MODEL = "Xenova/multilingual-e5-small";
const REVISION = "761b726dd34fb83930e26aab4e9ac3899aa1fa78";
const MAX_TOKENS = 256;
const BATCH_SIZE = 8;
const DIMENSIONS = 384;

env.allowLocalModels = false;

type Loaded = {
  tokenizer: Awaited<ReturnType<typeof AutoTokenizer.from_pretrained>>;
  model: Awaited<ReturnType<typeof AutoModel.from_pretrained>>;
};

let loading: Promise<Loaded> | null = null;

function load(): Promise<Loaded> {
  loading ??= (async () => {
    const progress = (info: { status: string; progress?: number; file?: string }) => {
      if (info.status === "progress" && typeof info.progress === "number") {
        self.postMessage({ type: "progress", file: info.file, progress: info.progress });
      }
    };
    const tokenizer = await AutoTokenizer.from_pretrained(MODEL, {
      revision: REVISION,
      progress_callback: progress,
    });
    const model = await AutoModel.from_pretrained(MODEL, {
      revision: REVISION,
      dtype: "q8",
      device: "wasm",
      progress_callback: progress,
    });
    self.postMessage({ type: "ready" });
    return { tokenizer, model };
  })().catch((error) => {
    loading = null;
    throw error;
  });
  return loading;
}

async function embedBatch(texts: string[]): Promise<Float32Array> {
  const { tokenizer, model } = await load();
  const inputs = tokenizer(texts, { padding: true, truncation: true, max_length: MAX_TOKENS });
  const output = await model(inputs);
  const hidden = output.last_hidden_state;
  const [batch, length, dimensions] = hidden.dims as number[];
  if (dimensions !== DIMENSIONS) {
    throw new Error("The search model returned vectors of the wrong size.");
  }
  const values = hidden.data as Float32Array;
  const mask = inputs.attention_mask.data as BigInt64Array;
  const vectors = new Float32Array(batch * DIMENSIONS);
  for (let row = 0; row < batch; row++) {
    let count = 0;
    const out = row * DIMENSIONS;
    for (let token = 0; token < length; token++) {
      if (mask[row * length + token] === BigInt(0)) {
        continue;
      }
      count++;
      const start = (row * length + token) * DIMENSIONS;
      for (let d = 0; d < DIMENSIONS; d++) {
        vectors[out + d] += values[start + d];
      }
    }
    let norm = 0;
    for (let d = 0; d < DIMENSIONS; d++) {
      vectors[out + d] /= Math.max(1, count);
      norm += vectors[out + d] * vectors[out + d];
    }
    norm = Math.sqrt(norm);
    if (norm > 0) {
      for (let d = 0; d < DIMENSIONS; d++) {
        vectors[out + d] /= norm;
      }
    }
  }
  return vectors;
}

async function embedAll(texts: string[]): Promise<Float32Array> {
  // Texts of similar length are batched together to waste less on padding.
  const order = texts.map((_, i) => i).sort((a, b) => texts[a].length - texts[b].length);
  const result = new Float32Array(texts.length * DIMENSIONS);
  for (let start = 0; start < order.length; start += BATCH_SIZE) {
    const batch = order.slice(start, start + BATCH_SIZE);
    const vectors = await embedBatch(batch.map((i) => texts[i]));
    batch.forEach((index, row) => {
      result.set(vectors.subarray(row * DIMENSIONS, (row + 1) * DIMENSIONS), index * DIMENSIONS);
    });
  }
  return result;
}

self.onmessage = async (event: MessageEvent<{ id: number; texts?: string[]; warm?: boolean }>) => {
  const { id, texts, warm } = event.data;
  try {
    if (warm) {
      await load();
      self.postMessage({ type: "result", id, vectors: new Float32Array(0) });
      return;
    }
    const vectors = await embedAll(texts ?? []);
    self.postMessage({ type: "result", id, vectors }, [vectors.buffer]);
  } catch (error) {
    self.postMessage({
      type: "error",
      id,
      message: error instanceof Error ? error.message : "The search model failed.",
    });
  }
};
