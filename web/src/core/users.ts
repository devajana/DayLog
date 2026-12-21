import { cleanName, nameKey } from './format';
import { uuid, type Store, type Tx } from './store';
import {
  ALLOWED_CHECK_IN_MINUTES, AppError, MAX_NAME_LENGTH, type Category, type ID, type Subcategory, type User, type UserSettings,
} from './types';

export const DEFAULT_CATEGORIES = [
  { name: 'Study', color: '#3340C4', icon: '📚', activities: ['Lecture', 'Self-study', 'Test'] },
  { name: 'Workout', color: '#E8742F', icon: '🏃', activities: ['Walk', 'Run', 'Strength training'] },
];
export const STUDY = 'Study';

/** Local profiles. Each gets the default categories when created. */
export class Users {
  constructor(private store: Store, private now: () => number) {}

  list(): User[] {
    return this.store.read((tx) => live(tx.all('users')).sort((a, b) => a.createdAt - b.createdAt || a.id.localeCompare(b.id)));
  }

  find(id: ID | null | undefined): User | undefined {
    if (!id) return undefined;
    return this.store.read((tx) => { const u = tx.get('users', id); return u && !u.deletedAt ? u : undefined; });
  }

  create(rawName: string): User {
    const name = validName(rawName);
    const now = this.now();
    return this.store.write((tx) => {
      checkUnique(tx, name);
      const user: User = { id: uuid(), name, settings: {}, createdAt: now, updatedAt: now, deletedAt: null };
      tx.put('users', user);
      seed(tx, user.id, now);
      return user;
    });
  }

  rename(id: ID, rawName: string): User {
    const name = validName(rawName);
    const now = this.now();
    return this.store.write((tx) => {
      const user = liveUser(tx, id);
      if (user.name === name) return user;
      checkUnique(tx, name, id);
      const next = { ...user, name, updatedAt: now };
      tx.put('users', next);
      return next;
    });
  }

  /** Soft-deletes the profile and everything that belongs to it, in one go. */
  remove(id: ID): void {
    const now = this.now();
    this.store.write((tx) => {
      liveUser(tx, id);
      for (const t of ['users', 'categories', 'subcategories', 'sessions', 'goals'] as const) {
        for (const row of tx.all(t)) {
          const owner = t === 'users' ? row.id : (row as { userId: ID }).userId;
          if (owner === id && !row.deletedAt) tx.put(t, { ...row, deletedAt: now, updatedAt: now } as never);
        }
      }
    });
  }

  updateSettings(id: ID, patch: Partial<UserSettings>): User {
    if (patch.weekStartsOn !== undefined && !(Number.isInteger(patch.weekStartsOn) && patch.weekStartsOn >= 1 && patch.weekStartsOn <= 7)) {
      throw new AppError('invalidWeekStart', 'Pick a day of the week.');
    }
    if (patch.checkInMinutes !== undefined && !ALLOWED_CHECK_IN_MINUTES.includes(patch.checkInMinutes)) {
      throw new AppError('invalidCheckInMinutes', 'Check-ins can be every 15, 30, 45 or 60 minutes.');
    }
    const now = this.now();
    return this.store.write((tx) => {
      const user = liveUser(tx, id);
      const settings = { ...user.settings, ...patch };
      if (JSON.stringify(settings) === JSON.stringify(user.settings)) return user;
      const next = { ...user, settings, updatedAt: now };
      tx.put('users', next);
      return next;
    });
  }
}

export function live<T extends { deletedAt: number | null }>(rows: T[]): T[] {
  return rows.filter((r) => r.deletedAt === null);
}

export function liveUser(tx: Tx, id: ID): User {
  const user = tx.get('users', id);
  if (!user || user.deletedAt) throw new AppError('notFound', 'That profile no longer exists.');
  return user;
}

function validName(raw: string): string {
  const r = cleanName(raw, MAX_NAME_LENGTH);
  if ('error' in r) throw new AppError(r.error.startsWith('Please') ? 'emptyName' : 'nameTooLong', r.error);
  return r.name;
}

function checkUnique(tx: Tx, name: string, except?: ID) {
  if (live(tx.all('users')).some((u) => u.id !== except && nameKey(u.name) === nameKey(name))) {
    throw new AppError('duplicateName', `There is already a profile called “${name}”.`);
  }
}

function seed(tx: Tx, userId: ID, now: number) {
  DEFAULT_CATEGORIES.forEach((spec, i) => {
    const cat: Category = {
      id: uuid(), userId, name: spec.name, color: spec.color, icon: spec.icon, sortOrder: i, archivedAt: null,
      createdAt: now, updatedAt: now, deletedAt: null,
    };
    tx.put('categories', cat);
    spec.activities.forEach((name, j) => {
      const sub: Subcategory = {
        id: uuid(), userId, categoryId: cat.id, kind: 'activity', name, sortOrder: j, archivedAt: null,
        createdAt: now, updatedAt: now, deletedAt: null,
      };
      tx.put('subcategories', sub);
    });
  });
}
