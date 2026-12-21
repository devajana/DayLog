import { TABLES, type ID, type TableName, type Tables } from './types';

export type Snapshot = { [K in TableName]: Tables[K][] };
export interface Change { table: TableName; row: Tables[TableName] }

/** Where rows live between visits. IndexedDB in the browser, memory in tests. */
export interface Persistence {
  load(): Promise<Snapshot>;
  save(changes: Change[]): Promise<void>;
}

export class MemoryPersistence implements Persistence {
  data: Snapshot = emptySnapshot();
  saves = 0;
  fail = false;
  async load() { return structuredClone(this.data); }
  async save(changes: Change[]) {
    if (this.fail) throw new Error('disk full');
    this.saves++;
    for (const c of changes) {
      const list = this.data[c.table] as Tables[TableName][];
      const i = list.findIndex((r) => r.id === c.row.id);
      if (i >= 0) list[i] = structuredClone(c.row); else list.push(structuredClone(c.row));
    }
  }
}

export function emptySnapshot(): Snapshot {
  return { users: [], categories: [], subcategories: [], sessions: [], goals: [] };
}

export interface Tx {
  get<K extends TableName>(table: K, id: ID): Tables[K] | undefined;
  all<K extends TableName>(table: K): Tables[K][];
  put<K extends TableName>(table: K, row: Tables[K]): void;
}

/**
 * All rows in memory (a profile's data is small), written through to `Persistence`.
 * `write` is all-or-nothing: if the callback throws, nothing it put is kept. Rows handed out are copies,
 * so screens can never change stored data by accident.
 */
export class Store {
  private tables: { [K in TableName]: Map<ID, Tables[K]> };
  private saving: Promise<void> = Promise.resolve();
  /** Last persistence failure (shown in Settings); null when fine. */
  saveError: string | null = null;
  private listeners = new Set<() => void>();

  constructor(private persistence: Persistence, snapshot: Snapshot = emptySnapshot()) {
    this.tables = {} as never;
    this.replace(snapshot);
  }

  static async open(persistence: Persistence): Promise<Store> {
    return new Store(persistence, await persistence.load());
  }

  /** Swaps in fresh data (another tab changed it). */
  replace(snapshot: Snapshot) {
    for (const t of TABLES) {
      const map = new Map<ID, never>();
      for (const row of snapshot[t] ?? []) map.set(row.id, structuredClone(row) as never);
      (this.tables as Record<string, Map<ID, unknown>>)[t] = map;
    }
    this.emit();
  }

  async reload() {
    await this.saving;
    this.replace(await this.persistence.load());
  }

  subscribe(fn: () => void) { this.listeners.add(fn); return () => { this.listeners.delete(fn); }; }
  private emit() { for (const fn of this.listeners) fn(); }

  read<T>(fn: (tx: Tx) => T): T {
    const tx: Tx = {
      get: (table, id) => clone(this.tables[table].get(id)),
      all: (table) => [...this.tables[table].values()].map((r) => clone(r)!),
      put: () => { throw new Error('read-only transaction'); },
    };
    return fn(tx);
  }

  write<T>(fn: (tx: Tx) => T): T {
    const pending = new Map<string, Change>();
    const key = (t: TableName, id: ID) => `${t}/${id}`;
    const tx: Tx = {
      get: (table, id) => {
        const p = pending.get(key(table, id));
        return clone((p ? p.row : this.tables[table].get(id)) as never);
      },
      all: (table) => {
        const merged = new Map(this.tables[table] as Map<ID, unknown>);
        for (const c of pending.values()) if (c.table === table) merged.set(c.row.id, c.row);
        return [...merged.values()].map((r) => clone(r as never)!);
      },
      put: (table, row) => { pending.set(key(table, row.id), { table, row: structuredClone(row) }); },
    };
    const result = fn(tx);
    if (pending.size > 0) {
      const changes = [...pending.values()];
      for (const c of changes) (this.tables[c.table] as Map<ID, unknown>).set(c.row.id, c.row);
      this.saving = this.saving.then(() => this.persistence.save(changes)).then(
        () => { this.saveError = null; },
        (e) => { this.saveError = `Could not save to this browser's storage: ${(e as Error).message}`; },
      );
      this.emit();
    }
    return result;
  }

  /** Resolves once everything written so far has reached storage. */
  flush() { return this.saving; }
}

function clone<T>(v: T | undefined): T | undefined {
  return v === undefined ? undefined : structuredClone(v);
}

export function uuid(): ID {
  return crypto.randomUUID().toUpperCase();
}
