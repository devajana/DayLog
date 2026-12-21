import { describe, expect, it } from 'vitest';
import { MemoryPersistence, Store, uuid } from '../../src/core/store';
import { IdbPersistence } from '../../src/core/idb';
import { DayLog, CurrentUser } from '../../src/core/app';
import type { User } from '../../src/core/types';

const user = (name: string): User => ({ id: uuid(), name, settings: {}, createdAt: 1, updatedAt: 1, deletedAt: null });

describe('Store', () => {
  it('commits a write and persists it', async () => {
    const p = new MemoryPersistence();
    const store = new Store(p);
    const u = user('A');
    store.write((tx) => tx.put('users', u));
    expect(store.read((tx) => tx.get('users', u.id))?.name).toBe('A');
    await store.flush();
    expect(p.data.users).toHaveLength(1);
    expect(p.saves).toBe(1);
  });

  it('keeps nothing from a write that throws', async () => {
    const p = new MemoryPersistence();
    const store = new Store(p);
    expect(() => store.write((tx) => { tx.put('users', user('A')); throw new Error('boom'); })).toThrow('boom');
    expect(store.read((tx) => tx.all('users'))).toHaveLength(0);
    await store.flush();
    expect(p.saves).toBe(0);
  });

  it('sees its own pending writes inside the transaction', () => {
    const store = new Store(new MemoryPersistence());
    const u = user('A');
    store.write((tx) => {
      tx.put('users', u);
      expect(tx.get('users', u.id)?.name).toBe('A');
      expect(tx.all('users')).toHaveLength(1);
      tx.put('users', { ...u, name: 'B' });
      expect(tx.all('users')[0].name).toBe('B');
    });
  });

  it('hands out copies, so callers cannot change stored rows', () => {
    const store = new Store(new MemoryPersistence());
    const u = user('A');
    store.write((tx) => tx.put('users', u));
    u.name = 'changed';
    const read = store.read((tx) => tx.get('users', u.id))!;
    read.name = 'changed again';
    expect(store.read((tx) => tx.get('users', u.id))?.name).toBe('A');
    expect(store.read((tx) => tx.get('users', 'missing'))).toBeUndefined();
  });

  it('refuses writes in a read transaction', () => {
    const store = new Store(new MemoryPersistence());
    expect(() => store.read((tx) => tx.put('users', user('A')))).toThrow('read-only');
  });

  it('reports a storage failure without losing the in-memory change', async () => {
    const p = new MemoryPersistence();
    p.fail = true;
    const store = new Store(p);
    store.write((tx) => tx.put('users', user('A')));
    await store.flush();
    expect(store.saveError).toContain('disk full');
    p.fail = false;
    store.write((tx) => tx.put('users', user('B')));
    await store.flush();
    expect(store.saveError).toBeNull();
  });

  it('notifies subscribers on change and on reload', async () => {
    const p = new MemoryPersistence();
    const store = await Store.open(p);
    let calls = 0;
    const off = store.subscribe(() => calls++);
    store.write((tx) => tx.put('users', user('A')));
    store.write(() => 0); // no changes, no event
    expect(calls).toBe(1);
    p.data.users.push(user('B'));
    await store.reload();
    expect(calls).toBe(2);
    expect(store.read((tx) => tx.all("users"))).toHaveLength(2);
    off();
    store.write((tx) => tx.put('users', user('C')));
    expect(calls).toBe(2);
  });

  it('makes upper-case UUIDs', () => {
    expect(uuid()).toMatch(/^[0-9A-F]{8}-[0-9A-F]{4}-4[0-9A-F]{3}-[89AB][0-9A-F]{3}-[0-9A-F]{12}$/);
  });
});

describe('IndexedDB persistence', () => {
  it('round-trips every table and survives reopening', async () => {
    const name = `test-${uuid()}`;
    const store = await Store.open(new IdbPersistence(name));
    const app = new DayLog(store, () => 1000);
    const u = app.users.create('Prak');
    const [study] = app.categories.categories(u.id);
    app.timer.start(u.id, { categoryId: study.id });
    app.goals.create(u.id, { categoryId: study.id, activityId: null, subjectId: null, metric: 'minutes', target: 60, period: 'daily', repeats: true, endAt: null });
    await store.flush();
    expect(store.saveError).toBeNull();

    const reopened = await Store.open(new IdbPersistence(name));
    const app2 = new DayLog(reopened, () => 1000);
    expect(app2.users.list().map((x) => x.name)).toEqual(['Prak']);
    expect(app2.categories.categories(u.id)).toHaveLength(2);
    expect(app2.timer.running(u.id)?.categoryId).toBe(study.id);
    expect(app2.goals.list(u.id)).toHaveLength(1);
  });

  it('tells other tabs about changes', async () => {
    const name = `test-${uuid()}`;
    let told = 0;
    const other = new IdbPersistence(name, () => { told++; });
    await other.load();
    const store = await Store.open(new IdbPersistence(name));
    store.write((tx) => tx.put('users', user('A')));
    await store.flush();
    await new Promise((r) => setTimeout(r, 50));
    expect(told).toBe(1);
  });
});

describe('CurrentUser', () => {
  it('remembers the profile and forgets a deleted one', () => {
    const store = new Store(new MemoryPersistence());
    const app = new DayLog(store, () => 1);
    const mem = new Map<string, string>();
    const storage = { getItem: (k: string) => mem.get(k) ?? null, setItem: (k: string, v: string) => { mem.set(k, v); }, removeItem: (k: string) => { mem.delete(k); } };
    const current = new CurrentUser(storage, app);
    expect(current.resolve()).toBeUndefined();
    const u = app.users.create('A');
    current.select(u.id);
    expect(current.resolve()?.id).toBe(u.id);
    app.users.remove(u.id);
    expect(current.resolve()).toBeUndefined();
    expect(mem.size).toBe(0);
    current.select('junk');
    current.clear();
    expect(mem.size).toBe(0);
  });
});
