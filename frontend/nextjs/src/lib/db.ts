/**
 * Browser storage for GistBox: one IndexedDB database with a store for JSON
 * values and one for binary data (search vectors). Keys follow the names
 * used in Google Drive sync, such as "pack-<id>" and "doc-<id>".
 */

const DB_NAME = "gistbox";
const DB_VERSION = 1;
const JSON_STORE = "json";
const BINARY_STORE = "binary";

let opening: Promise<IDBDatabase> | null = null;

function openDb(): Promise<IDBDatabase> {
  if (opening) {
    return opening;
  }
  opening = new Promise((resolve, reject) => {
    const request = indexedDB.open(DB_NAME, DB_VERSION);
    request.onupgradeneeded = () => {
      const db = request.result;
      if (!db.objectStoreNames.contains(JSON_STORE)) {
        db.createObjectStore(JSON_STORE);
      }
      if (!db.objectStoreNames.contains(BINARY_STORE)) {
        db.createObjectStore(BINARY_STORE);
      }
    };
    request.onsuccess = () => resolve(request.result);
    request.onerror = () => {
      opening = null;
      reject(request.error ?? new Error("Browser storage could not be opened."));
    };
  });
  return opening;
}

function run<T>(
  storeName: string,
  mode: IDBTransactionMode,
  action: (store: IDBObjectStore) => IDBRequest<T>,
): Promise<T> {
  return openDb().then(
    (db) =>
      new Promise<T>((resolve, reject) => {
        const transaction = db.transaction(storeName, mode);
        const request = action(transaction.objectStore(storeName));
        transaction.oncomplete = () => resolve(request.result);
        transaction.onerror = () =>
          reject(transaction.error ?? new Error("Browser storage failed."));
        transaction.onabort = () =>
          reject(
            transaction.error ??
              new Error("There is not enough space in this browser to save it."),
          );
      }),
  );
}

export async function getJson<T>(key: string): Promise<T | undefined> {
  return (await run<T | undefined>(JSON_STORE, "readonly", (s) => s.get(key))) ?? undefined;
}

export function putJson(key: string, value: unknown): Promise<IDBValidKey> {
  return run(JSON_STORE, "readwrite", (s) => s.put(value, key));
}

export function deleteJson(key: string): Promise<undefined> {
  return run(JSON_STORE, "readwrite", (s) => s.delete(key));
}

export async function jsonKeys(prefix: string): Promise<string[]> {
  const keys = await run<IDBValidKey[]>(JSON_STORE, "readonly", (s) =>
    s.getAllKeys(IDBKeyRange.bound(prefix, `${prefix}\uffff`)),
  );
  return keys.map(String);
}

export async function getBinary(key: string): Promise<ArrayBuffer | undefined> {
  return (
    (await run<ArrayBuffer | undefined>(BINARY_STORE, "readonly", (s) => s.get(key))) ??
    undefined
  );
}

export function putBinary(key: string, value: ArrayBuffer): Promise<IDBValidKey> {
  return run(BINARY_STORE, "readwrite", (s) => s.put(value, key));
}

export function deleteBinary(key: string): Promise<undefined> {
  return run(BINARY_STORE, "readwrite", (s) => s.delete(key));
}
