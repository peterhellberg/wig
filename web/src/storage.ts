import type { MemoryFs, MemoryFsChange } from "unkernel/web";

// Files under WIG_ROOT live in a MemoryFs mounted over 9p. This module keeps
// that tree in IndexedDB, so a reload starts where the last one left off.

const DB_NAME = "wig-playground";
const DB_VERSION = 1;
const STORE = "entries";
const SAVE_DELAY_MS = 300;

// Always come from the current build: the compiler is several MB and changes
// between deployments, and the scripts, examples and docs are part of the
// playground.
const RESERVED = [
  "/wig",
  "/run",
  "/call",
  "/WIG.md",
  "/bounce.wig",
  "/ember_moth.wig",
  "/smoke.wig",
  "/tour.wig",
];

type Saved =
  | { kind: "file"; data: Uint8Array; mode: number }
  | { kind: "dir"; mode: number }
  | { kind: "link"; target: string }
  | { kind: "tombstone" };

let dbPromise: Promise<IDBDatabase> | undefined;

function openDb(): Promise<IDBDatabase> {
  if (dbPromise) return dbPromise;

  dbPromise = new Promise<IDBDatabase>((resolve, reject) => {
    if (typeof indexedDB === "undefined") {
      reject(new Error("IndexedDB is unavailable"));
      return;
    }

    const request = indexedDB.open(DB_NAME, DB_VERSION);
    request.onupgradeneeded = () => {
      if (!request.result.objectStoreNames.contains(STORE)) {
        request.result.createObjectStore(STORE);
      }
    };
    request.onsuccess = () => {
      const db = request.result;
      db.onversionchange = () => {
        db.close();
        dbPromise = undefined;
      };
      resolve(db);
    };
    request.onerror = () =>
      reject(request.error ?? new Error("could not open IndexedDB"));
    request.onblocked = () =>
      reject(new Error("IndexedDB is blocked by another tab"));
  });

  dbPromise.catch(() => {
    dbPromise = undefined;
  });
  return dbPromise;
}

function request<T>(req: IDBRequest<T>): Promise<T> {
  return new Promise((resolve, reject) => {
    req.onsuccess = () => resolve(req.result);
    req.onerror = () =>
      reject(req.error ?? new Error("IndexedDB request failed"));
  });
}

function done(tx: IDBTransaction): Promise<void> {
  return new Promise((resolve, reject) => {
    tx.oncomplete = () => resolve();
    tx.onerror = () =>
      reject(tx.error ?? new Error("IndexedDB transaction failed"));
    tx.onabort = () =>
      reject(tx.error ?? new Error("IndexedDB transaction aborted"));
  });
}

function isReserved(path: string): boolean {
  return RESERVED.some((root) => path === root || path.startsWith(`${root}/`));
}

function join(dir: string, name: string): string {
  return dir === "/" ? `/${name}` : `${dir}/${name}`;
}

function depth(path: string): number {
  return path.split("/").filter(Boolean).length;
}

async function readAll(): Promise<Map<string, Saved>> {
  const db = await openDb();
  const tx = db.transaction(STORE, "readonly");
  const store = tx.objectStore(STORE);
  const [keys, values] = await Promise.all([
    request(store.getAllKeys()),
    request(store.getAll()),
  ]);
  return new Map(keys.map((key, index) => [String(key), values[index] as Saved]));
}

async function allKeys(db: IDBDatabase): Promise<string[]> {
  const tx = db.transaction(STORE, "readonly");
  const keys = await request(tx.objectStore(STORE).getAllKeys());
  return keys.map(String);
}

function collect(
  mem: MemoryFs,
  path: string,
  out: Map<string, Saved>,
  recursive: boolean,
): void {
  if (isReserved(path)) return;

  const attr = mem.stat(path);
  if (!attr) return;

  if (attr.type === "dir") {
    out.set(path, { kind: "dir", mode: attr.mode ?? 0o755 });
    if (recursive) {
      for (const name of mem.list(path)) {
        collect(mem, join(path, name), out, true);
      }
    }
  } else if (attr.type === "symlink") {
    out.set(path, { kind: "link", target: mem.readlink(path) });
  } else {
    out.set(path, {
      kind: "file",
      data: mem.readFile(path),
      mode: attr.mode ?? 0o644,
    });
  }
}

// Put the saved tree back over the freshly seeded defaults. Saved edits win,
// and tombstones hide bundled files the user deleted.
export async function restoreFiles(mem: MemoryFs): Promise<void> {
  const saved = await readAll();
  const tombstones = new Set(
    [...saved]
      .filter(([, entry]) => entry.kind === "tombstone")
      .map(([path]) => path),
  );
  const underTombstone = (path: string): boolean => {
    for (const dead of tombstones) {
      if (path === dead || path.startsWith(`${dead}/`)) return true;
    }
    return false;
  };

  const entries = [...saved].sort(([a], [b]) => depth(a) - depth(b));
  for (const [path, entry] of entries) {
    if (isReserved(path)) continue;

    if (entry.kind === "tombstone") {
      if (mem.exists(path)) mem.rm(path, { recursive: true, force: true });
    } else if (!underTombstone(path)) {
      const attr = mem.exists(path) ? mem.stat(path) : undefined;

      if (entry.kind === "dir") {
        if (attr && attr.type !== "dir") {
          mem.rm(path, { recursive: true, force: true });
        }
        mem.mkdirp(path, { mode: entry.mode });
      } else if (entry.kind === "link") {
        if (attr?.type === "dir") {
          mem.rm(path, { recursive: true, force: true });
        }
        mem.writeLink(path, entry.target);
      } else {
        if (attr?.type === "dir") {
          mem.rm(path, { recursive: true, force: true });
        }
        mem.writeFile(path, entry.data, { mode: entry.mode });
      }
    }
  }
}

// Follow the guest's changes and save them in batches. Returns a cleanup
// function; a storage failure only disables saving, it never stops the shell.
export function watchFiles(mem: MemoryFs): () => Promise<void> {
  const toSave = new Set<string>();
  const toDelete = new Set<string>();
  let timer: number | undefined;
  let chain = Promise.resolve();
  let warned = false;
  let stopped = false;

  const warn = (error: unknown): void => {
    if (warned) return;
    warned = true;
    console.warn("wig playground: files will not be saved:", error);
  };

  const flush = async (): Promise<void> => {
    if (stopped) return;

    const save = [...toSave];
    const remove = [...toDelete];
    toSave.clear();
    toDelete.clear();
    if (save.length === 0 && remove.length === 0) return;

    const entries = new Map<string, Saved>();
    for (const path of save) {
      if (mem.exists(path)) collect(mem, path, entries, true);
      else remove.push(path);
    }

    const db = await openDb();
    const keys = await allKeys(db);
    const deleting = new Set<string>();
    for (const path of remove) {
      for (const key of keys) {
        if (key === path || key.startsWith(`${path}/`)) deleting.add(key);
      }
    }
    for (const path of remove) {
      const recreated = [...entries.keys()].some(
        (key) => key === path || key.startsWith(`${path}/`),
      );
      if (!recreated) entries.set(path, { kind: "tombstone" });
    }
    for (const key of entries.keys()) deleting.delete(key);

    const tx = db.transaction(STORE, "readwrite");
    const complete = done(tx);
    const store = tx.objectStore(STORE);
    for (const key of deleting) store.delete(key);
    for (const [key, value] of entries) store.put(value, key);
    await complete;
  };

  const schedule = (): void => {
    if (stopped || timer !== undefined) return;
    timer = window.setTimeout(() => {
      timer = undefined;
      chain = chain.then(flush).catch(warn);
    }, SAVE_DELAY_MS);
  };

  const flushNow = (): void => {
    if (timer !== undefined) {
      window.clearTimeout(timer);
      timer = undefined;
    }
    chain = chain.then(flush).catch(warn);
  };

  const off = mem.onChange((change: MemoryFsChange) => {
    if (change.type === "remove") {
      if (!isReserved(change.path)) toDelete.add(change.path);
    } else if (change.type === "rename" && change.to) {
      if (!isReserved(change.path)) toDelete.add(change.path);
      if (!isReserved(change.to)) {
        toDelete.add(change.to);
        toSave.add(change.to);
      }
    } else if (!isReserved(change.path)) {
      toSave.add(change.path);
    }
    schedule();
  });

  const onVisibility = (): void => {
    if (document.visibilityState === "hidden") flushNow();
  };
  window.addEventListener("pagehide", flushNow);
  document.addEventListener("visibilitychange", onVisibility);

  return async () => {
    stopped = true;
    if (timer !== undefined) {
      window.clearTimeout(timer);
      timer = undefined;
    }
    toSave.clear();
    toDelete.clear();
    off();
    window.removeEventListener("pagehide", flushNow);
    document.removeEventListener("visibilitychange", onVisibility);
    await chain;
  };
}

export async function resetFiles(): Promise<void> {
  const db = await openDb();
  const tx = db.transaction(STORE, "readwrite");
  const complete = done(tx);
  tx.objectStore(STORE).clear();
  await complete;
}
