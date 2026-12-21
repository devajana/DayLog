import type { Store } from './store';
import { AppError, TABLES, type TableName, type Tables } from './types';

export const BACKUP_FORMAT = 'daylog-backup';
export const BACKUP_VERSION = 1;

export interface Backup {
  format: typeof BACKUP_FORMAT;
  version: number;
  exportedAt: number;
  tables: { [K in TableName]: Tables[K][] };
}

/** Everything on this device (every profile, deleted rows included so a restore keeps deletions). */
export function exportBackup(store: Store, now: number): Backup {
  return store.read((tx) => {
    const tables = {} as Backup['tables'];
    for (const t of TABLES) (tables as Record<string, unknown>)[t] = tx.all(t);
    return { format: BACKUP_FORMAT, version: BACKUP_VERSION, exportedAt: now, tables };
  });
}

const REQUIRED: Record<TableName, string[]> = {
  users: ['name', 'settings'],
  categories: ['userId', 'name', 'color', 'sortOrder'],
  subcategories: ['userId', 'categoryId', 'kind', 'name', 'sortOrder'],
  sessions: ['userId', 'categoryId', 'startAt', 'checkInInterval', 'checkInsAnswered'],
  goals: ['seriesId', 'userId', 'categoryId', 'metric', 'target', 'period', 'startAt', 'effectiveFrom', 'status'],
};

export interface ImportResult { added: number; updated: number; skipped: number }

/**
 * Merges a backup into this device: rows are matched by id and the newer `updatedAt` wins, so importing the same
 * file twice changes nothing. A running session is only imported if the profile has no other running session.
 */
export function importBackup(store: Store, text: string): ImportResult {
  let data: Backup;
  try { data = JSON.parse(text); } catch { throw new AppError('badBackup', "That file isn't a DayLog backup."); }
  if (!data || data.format !== BACKUP_FORMAT || typeof data.tables !== 'object') throw new AppError('badBackup', "That file isn't a DayLog backup.");
  if (data.version > BACKUP_VERSION) throw new AppError('newerBackup', 'This backup comes from a newer DayLog. Update the page and try again.');
  const result: ImportResult = { added: 0, updated: 0, skipped: 0 };
  store.write((tx) => {
    for (const t of TABLES) {
      for (const raw of data.tables[t] ?? []) {
        const row = raw as unknown as Record<string, unknown>;
        const valid = typeof row?.id === 'string' && typeof row.updatedAt === 'number' && typeof row.createdAt === 'number'
          && REQUIRED[t].every((k) => row[k] !== undefined);
        if (!valid) { result.skipped++; continue; }
        const normal = { deletedAt: null, ...row } as Record<string, unknown>;
        if (t === 'sessions') {
          Object.assign(normal, { checkInsShown: row.checkInsShown ?? 0, checkInShownAt: row.checkInShownAt ?? null, note: row.note ?? null });
          if (normal.endAt === null && normal.deletedAt === null) {
            const other = tx.all('sessions').find((s) => s.userId === normal.userId && s.endAt === null && !s.deletedAt && s.id !== normal.id);
            if (other) { result.skipped++; continue; }
          }
        }
        const existing = tx.get(t, row.id as string);
        if (existing && existing.updatedAt >= (row.updatedAt as number)) { result.skipped++; continue; }
        tx.put(t, normal as never);
        if (existing) result.updated++; else result.added++;
      }
    }
  });
  return result;
}
