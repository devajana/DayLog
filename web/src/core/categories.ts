import { cleanName, nameKey } from './format';
import { uuid, type Store, type Tx } from './store';
import { live, liveUser, STUDY } from './users';
import { AppError, MAX_NAME_LENGTH, type Category, type ID, type Subcategory, type SubcategoryKind } from './types';

export const COLORS = ['#3340C4', '#E8742F', '#1F9D6B', '#C2338A', '#7A4CD9', '#D4A017', '#2C8FB8', '#D2453B'];

const err = {
  notFound: () => new AppError('notFound', 'That item no longer exists.'),
  duplicate: (n: string) => new AppError('duplicateName', `“${n}” already exists.`),
  duplicateArchived: (n: string) => new AppError('duplicateArchivedName', `“${n}” is archived. Restore it from the Archived section instead.`),
  hasHistory: () => new AppError('hasHistory', "This has logged sessions, so it can't be deleted. Archive it instead: it disappears from the pickers and your history stays."),
  timerRunning: () => new AppError('timerRunning', 'A timer is running in this category. Stop it first.'),
  reorder: () => new AppError('reorderMismatch', 'The list changed while you were reordering. Please try again.'),
  color: (c: string) => new AppError('invalidColor', `That color isn't valid (${c}).`),
};

const byOrder = <T extends { sortOrder: number; createdAt: number; id: string }>(a: T, b: T) =>
  a.sortOrder - b.sortOrder || a.createdAt - b.createdAt || a.id.localeCompare(b.id);

/**
 * A profile's categories and their subjects and activities. Names are 1...40 characters and unique ignoring case
 * among live items of the same scope. Archiving hides an item from pickers but keeps history. Delete is only for
 * items no session uses.
 */
export class Categories {
  constructor(private store: Store, private now: () => number) {}

  categories(userId: ID, includeArchived = false): Category[] {
    return this.store.read((tx) =>
      live(tx.all('categories')).filter((c) => c.userId === userId && (includeArchived || !c.archivedAt)).sort(byOrder));
  }

  subcategories(userId: ID, categoryId: ID, kind?: SubcategoryKind, includeArchived = false): Subcategory[] {
    return this.store.read((tx) => live(tx.all('subcategories'))
      .filter((s) => s.userId === userId && s.categoryId === categoryId && (!kind || s.kind === kind) && (includeArchived || !s.archivedAt))
      .sort(byOrder));
  }

  /** Every category and sub category of the profile, archived included (for names in history). */
  lookup(userId: ID): { categories: Map<ID, Category>; subs: Map<ID, Subcategory> } {
    return this.store.read((tx) => ({
      categories: new Map(tx.all('categories').filter((c) => c.userId === userId).map((c) => [c.id, c])),
      subs: new Map(tx.all('subcategories').filter((s) => s.userId === userId).map((s) => [s.id, s])),
    }));
  }

  /** Ids used by at least one live session (Delete is offered only for the others). */
  idsWithHistory(userId: ID): Set<ID> {
    return this.store.read((tx) => {
      const ids = new Set<ID>();
      for (const s of live(tx.all('sessions'))) {
        if (s.userId !== userId) continue;
        ids.add(s.categoryId);
        if (s.subjectId) ids.add(s.subjectId);
        if (s.activityId) ids.add(s.activityId);
      }
      return ids;
    });
  }

  /** The Study category while the profile has no subjects at all; else undefined (no prompt). */
  firstSubjectPromptCategory(userId: ID): Category | undefined {
    return this.store.read((tx) => {
      if (live(tx.all('subcategories')).some((s) => s.userId === userId && s.kind === 'subject')) return undefined;
      return live(tx.all('categories')).find((c) => c.userId === userId && !c.archivedAt && nameKey(c.name) === nameKey(STUDY));
    });
  }

  addCategory(userId: ID, rawName: string, color: string, icon: string | null = null): Category {
    const name = valid(rawName);
    checkColor(color);
    const now = this.now();
    return this.store.write((tx) => {
      liveUser(tx, userId);
      const siblings = live(tx.all('categories')).filter((c) => c.userId === userId);
      checkUnique(siblings, name);
      const cat: Category = {
        id: uuid(), userId, name, color, icon: cleanIcon(icon), archivedAt: null,
        sortOrder: nextOrder(siblings.filter((c) => !c.archivedAt)), createdAt: now, updatedAt: now, deletedAt: null,
      };
      tx.put('categories', cat);
      return cat;
    });
  }

  renameCategory(userId: ID, id: ID, rawName: string): Category {
    const name = valid(rawName);
    return this.change('categories', userId, id, (tx, cat) => {
      if (cat.name === name) return null;
      checkUnique(live(tx.all('categories')).filter((c) => c.userId === userId), name, id);
      return { ...cat, name };
    });
  }

  updateCategoryAppearance(userId: ID, id: ID, color: string, icon: string | null): Category {
    checkColor(color);
    return this.change('categories', userId, id, (_tx, cat) => {
      const i = cleanIcon(icon);
      return cat.color === color && cat.icon === i ? null : { ...cat, color, icon: i };
    });
  }

  archiveCategory(userId: ID, id: ID): Category {
    return this.change('categories', userId, id, (tx, cat) => {
      if (cat.archivedAt) return null;
      if (live(tx.all('sessions')).some((s) => s.categoryId === id && s.endAt === null)) throw err.timerRunning();
      return { ...cat, archivedAt: this.now() };
    });
  }

  restoreCategory(userId: ID, id: ID): Category {
    return this.change('categories', userId, id, (tx, cat) => {
      if (!cat.archivedAt) return null;
      const active = live(tx.all('categories')).filter((c) => c.userId === userId && !c.archivedAt);
      checkUnique(active, cat.name, id);
      return { ...cat, archivedAt: null, sortOrder: nextOrder(active) };
    });
  }

  reorderCategories(userId: ID, orderedIds: ID[]): void {
    const now = this.now();
    this.store.write((tx) => {
      const active = live(tx.all('categories')).filter((c) => c.userId === userId && !c.archivedAt);
      reorder(tx, 'categories', active, orderedIds, now);
    });
  }

  deleteCategory(userId: ID, id: ID): void {
    const now = this.now();
    this.store.write((tx) => {
      const cat = owned(tx.get('categories', id), userId);
      if (live(tx.all('sessions')).some((s) => s.categoryId === id)) throw err.hasHistory();
      tx.put('categories', { ...cat, deletedAt: now, updatedAt: now });
      for (const s of live(tx.all('subcategories'))) if (s.categoryId === id) tx.put('subcategories', { ...s, deletedAt: now, updatedAt: now });
      for (const g of live(tx.all('goals'))) if (g.categoryId === id) tx.put('goals', { ...g, deletedAt: now, updatedAt: now });
    });
  }

  addSubcategory(userId: ID, categoryId: ID, kind: SubcategoryKind, rawName: string): Subcategory {
    const name = valid(rawName);
    const now = this.now();
    return this.store.write((tx) => {
      owned(tx.get('categories', categoryId), userId);
      const siblings = live(tx.all('subcategories')).filter((s) => s.categoryId === categoryId && s.kind === kind);
      checkUnique(siblings, name);
      const sub: Subcategory = {
        id: uuid(), userId, categoryId, kind, name, archivedAt: null, sortOrder: nextOrder(siblings.filter((s) => !s.archivedAt)),
        createdAt: now, updatedAt: now, deletedAt: null,
      };
      tx.put('subcategories', sub);
      return sub;
    });
  }

  renameSubcategory(userId: ID, id: ID, rawName: string): Subcategory {
    const name = valid(rawName);
    return this.change('subcategories', userId, id, (tx, sub) => {
      if (sub.name === name) return null;
      checkUnique(live(tx.all('subcategories')).filter((s) => s.categoryId === sub.categoryId && s.kind === sub.kind), name, id);
      return { ...sub, name };
    });
  }

  archiveSubcategory(userId: ID, id: ID): Subcategory {
    return this.change('subcategories', userId, id, (_tx, sub) => (sub.archivedAt ? null : { ...sub, archivedAt: this.now() }));
  }

  restoreSubcategory(userId: ID, id: ID): Subcategory {
    return this.change('subcategories', userId, id, (tx, sub) => {
      if (!sub.archivedAt) return null;
      const active = live(tx.all('subcategories')).filter((s) => s.categoryId === sub.categoryId && s.kind === sub.kind && !s.archivedAt);
      checkUnique(active, sub.name, id);
      return { ...sub, archivedAt: null, sortOrder: nextOrder(active) };
    });
  }

  reorderSubcategories(userId: ID, categoryId: ID, kind: SubcategoryKind, orderedIds: ID[]): void {
    const now = this.now();
    this.store.write((tx) => {
      const active = live(tx.all('subcategories')).filter((s) => s.userId === userId && s.categoryId === categoryId && s.kind === kind && !s.archivedAt);
      reorder(tx, 'subcategories', active, orderedIds, now);
    });
  }

  deleteSubcategory(userId: ID, id: ID): void {
    const now = this.now();
    this.store.write((tx) => {
      const sub = owned(tx.get('subcategories', id), userId);
      if (live(tx.all('sessions')).some((s) => s.subjectId === id || s.activityId === id)) throw err.hasHistory();
      tx.put('subcategories', { ...sub, deletedAt: now, updatedAt: now });
      for (const g of live(tx.all('goals'))) if (g.subjectId === id || g.activityId === id) tx.put('goals', { ...g, deletedAt: now, updatedAt: now });
    });
  }

  private change<K extends 'categories' | 'subcategories'>(
    table: K, userId: ID, id: ID, fn: (tx: Tx, row: K extends 'categories' ? Category : Subcategory) => (K extends 'categories' ? Category : Subcategory) | null,
  ) {
    const now = this.now();
    return this.store.write((tx) => {
      const row = owned(tx.get(table, id) as never, userId) as never;
      const next = fn(tx, row);
      if (!next) return row;
      const updated = { ...(next as object), updatedAt: now } as never;
      tx.put(table, updated);
      return updated as K extends 'categories' ? Category : Subcategory;
    });
  }
}

function owned<T extends { userId: ID; deletedAt: number | null }>(row: T | undefined, userId: ID): T {
  if (!row || row.deletedAt || row.userId !== userId) throw err.notFound();
  return row;
}

function valid(raw: string): string {
  const r = cleanName(raw, MAX_NAME_LENGTH);
  if ('error' in r) throw new AppError(r.error.startsWith('Please') ? 'emptyName' : 'nameTooLong', r.error);
  return r.name;
}

function checkColor(color: string) {
  if (!/^#[0-9A-Fa-f]{6}$/.test(color)) throw err.color(color);
}

function cleanIcon(icon: string | null): string | null {
  const t = icon?.trim();
  return t ? [...t].slice(0, 2).join('') : null;
}

function checkUnique(items: { id: ID; name: string; archivedAt: number | null }[], name: string, except?: ID) {
  const clash = items.find((i) => i.id !== except && nameKey(i.name) === nameKey(name));
  if (!clash) return;
  throw clash.archivedAt ? err.duplicateArchived(clash.name) : err.duplicate(clash.name);
}

function nextOrder(items: { sortOrder: number }[]): number {
  return items.reduce((m, i) => Math.max(m, i.sortOrder + 1), 0);
}

function reorder<K extends 'categories' | 'subcategories'>(tx: Tx, table: K, active: (Category | Subcategory)[], ids: ID[], now: number) {
  const set = new Set(ids);
  if (ids.length !== active.length || set.size !== ids.length || !active.every((a) => set.has(a.id))) throw err.reorder();
  ids.forEach((id, i) => {
    const row = active.find((a) => a.id === id)!;
    if (row.sortOrder !== i) tx.put(table, { ...row, sortOrder: i, updatedAt: now } as never);
  });
}
