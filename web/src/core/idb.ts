import { openDB, type IDBPDatabase } from 'idb';
import { emptySnapshot, type Change, type Persistence, type Snapshot } from './store';
import { TABLES } from './types';

export const DB_NAME = 'daylog';
/** v1: one object store per table, keyed by id. */
export const DB_VERSION = 1;

/** Browser storage (IndexedDB). Tells other open tabs when something changed. */
export class IdbPersistence implements Persistence {
  private db: Promise<IDBPDatabase>;
  private channel: BroadcastChannel | null;

  constructor(name = DB_NAME, onOtherTabChange?: () => void) {
    this.db = openDB(name, DB_VERSION, {
      upgrade(db) {
        for (const t of TABLES) if (!db.objectStoreNames.contains(t)) db.createObjectStore(t, { keyPath: 'id' });
      },
    });
    this.channel = typeof BroadcastChannel !== 'undefined' ? new BroadcastChannel(`${name}-changes`) : null;
    if (this.channel && onOtherTabChange) this.channel.onmessage = () => onOtherTabChange();
  }

  async load(): Promise<Snapshot> {
    const db = await this.db;
    const snap = emptySnapshot();
    const tx = db.transaction(TABLES, 'readonly');
    for (const t of TABLES) (snap as Record<string, unknown[]>)[t] = await tx.objectStore(t).getAll();
    await tx.done;
    return snap;
  }

  async save(changes: Change[]): Promise<void> {
    const db = await this.db;
    const tx = db.transaction(TABLES, 'readwrite');
    for (const c of changes) tx.objectStore(c.table).put(c.row);
    await tx.done;
    this.channel?.postMessage('changed');
  }
}

/** Asks the browser not to clear this site's storage when space runs low. */
export async function requestPersistentStorage(): Promise<boolean> {
  try { return (await navigator.storage?.persist?.()) ?? false; } catch { return false; }
}
