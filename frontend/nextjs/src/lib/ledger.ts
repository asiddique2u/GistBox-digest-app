/**
 * When each synced item last changed in this browser, and which were
 * deleted. Google Drive sync compares these times with Drive's to decide
 * which side is newer.
 */
import { getJson, putJson } from "./db";

export type LedgerEntry = { updatedAt: number; deleted?: boolean };
type Ledger = Record<string, LedgerEntry>;

const KEY = "sync-ledger";
let cache: Ledger | null = null;
let writes: Promise<unknown> = Promise.resolve();
const listeners = new Set<() => void>();

async function load(): Promise<Ledger> {
  cache ??= (await getJson<Ledger>(KEY)) ?? {};
  return cache;
}

function save(): Promise<unknown> {
  writes = writes.then(() => putJson(KEY, cache ?? {})).catch(() => undefined);
  return writes;
}

/** Called after something changes, so sync can start soon. */
export function onLocalChange(listener: () => void): () => void {
  listeners.add(listener);
  return () => listeners.delete(listener);
}

export async function markChanged(key: string, at = Date.now()): Promise<void> {
  const ledger = await load();
  ledger[key] = { updatedAt: at };
  await save();
  listeners.forEach((l) => l());
}

export async function markDeleted(key: string, at = Date.now()): Promise<void> {
  const ledger = await load();
  ledger[key] = { updatedAt: at, deleted: true };
  await save();
  listeners.forEach((l) => l());
}

/** Records what sync applied from Drive, without starting another sync. */
export async function setEntry(key: string, entry: LedgerEntry): Promise<void> {
  const ledger = await load();
  ledger[key] = entry;
  await save();
}

export async function entries(): Promise<Ledger> {
  return { ...(await load()) };
}
