import { uuid, type Store, type Tx } from './store';
import { activeCategory, activeSub, cleanNote, detailsIn, runningIn, timerErrors, type SessionDetails } from './timer';
import { live } from './users';
import { AppError, type ID, type Session } from './types';

export interface SessionEdit {
  startAt: number;
  /** null for a running session. */
  endAt: number | null;
  categoryId: ID;
  subjectId: ID | null;
  activityId: ID | null;
  note: string | null;
}

export const editErrors = {
  startInFuture: () => new AppError('startInFuture', "The start time can't be in the future."),
  endBeforeStart: () => new AppError('endBeforeStart', "The end time can't be before the start."),
  endInFuture: () => new AppError('endInFuture', "The end time can't be in the future."),
  runningEnd: () => new AppError('runningSessionCannotHaveEnd', 'This timer is still running. Stop it to set an end time.'),
  missingEnd: () => new AppError('missingEnd', 'A finished session needs an end time.'),
};

export const SEARCH_LIMIT = 100;

/**
 * Editing, adding, deleting (with undo) and searching past sessions.
 * - Times: start <= now; finished sessions need start <= end <= now; a running session has no end.
 * - Unchanged category, subject and activity are always allowed (even if archived since); new ones must be active.
 * - Overlaps are allowed but reported, so the screen can warn first.
 * - Moving a running session's start answers the check-ins that would already be due (the user is right there).
 * - The end reason is kept, so an auto-ended session stays marked after its end time is corrected.
 */
export class Editor {
  constructor(private store: Store, private now: () => number) {}

  session(userId: ID, id: ID): SessionDetails {
    return this.store.read((tx) => detailsIn(tx, liveSession(tx, userId, id)));
  }

  overlaps(userId: ID, start: number, end: number | null, excluding?: ID): SessionDetails[] {
    const now = this.now();
    const e = end ?? now;
    return this.store.read((tx) => live(tx.all('sessions'))
      .filter((s) => s.userId === userId && s.id !== excluding && s.startAt < e && (s.endAt ?? now) > start)
      .sort((a, b) => a.startAt - b.startAt).map((s) => detailsIn(tx, s)));
  }

  save(userId: ID, sessionId: ID, edit: SessionEdit): Session {
    const note = cleanNote(edit.note);
    const now = this.now();
    return this.store.write((tx) => {
      const s = liveSession(tx, userId, sessionId);
      checkTimes(s.endAt === null, edit, now);
      checkChoices(tx, userId, s, edit);
      const next: Session = {
        ...s, startAt: edit.startAt, endAt: edit.endAt, categoryId: edit.categoryId, subjectId: edit.subjectId,
        activityId: edit.activityId, note,
      };
      if (s.endAt === null && edit.startAt !== s.startAt) {
        const due = Math.floor((now - edit.startAt) / s.checkInInterval);
        next.checkInsAnswered = Math.max(0, due);
        next.checkInsShown = Math.max(0, due);
        next.checkInShownAt = null;
      }
      if (JSON.stringify(next) === JSON.stringify(s)) return s;
      next.updatedAt = now;
      tx.put('sessions', next);
      return next;
    });
  }

  /** "+ Add a manual entry": a finished session after the fact. */
  addManual(userId: ID, entry: SessionEdit): Session {
    const note = cleanNote(entry.note);
    const now = this.now();
    return this.store.write((tx) => {
      checkTimes(false, entry, now);
      if (!activeCategory(tx, userId, entry.categoryId)) throw timerErrors.category();
      if (entry.subjectId && !activeSub(tx, userId, entry.categoryId, entry.subjectId, 'subject')) throw timerErrors.subject();
      if (entry.activityId && !activeSub(tx, userId, entry.categoryId, entry.activityId, 'activity')) throw timerErrors.activity();
      const user = tx.get('users', userId);
      const s: Session = {
        id: uuid(), userId, categoryId: entry.categoryId, subjectId: entry.subjectId, activityId: entry.activityId,
        startAt: entry.startAt, endAt: entry.endAt, endReason: 'manual', checkInInterval: (user?.settings.checkInMinutes ?? 30) * 60,
        checkInsAnswered: 0, checkInsShown: 0, checkInShownAt: null, note, createdAt: now, updatedAt: now, deletedAt: null,
      };
      tx.put('sessions', s);
      return s;
    });
  }

  /** Soft-deletes a session. Keep the id for `restore`. */
  remove(userId: ID, sessionId: ID): Session {
    const now = this.now();
    return this.store.write((tx) => {
      const s = liveSession(tx, userId, sessionId);
      const next = { ...s, deletedAt: now, updatedAt: now };
      tx.put('sessions', next);
      return next;
    });
  }

  /** Undo of `remove`. A running one comes back running, unless another timer started since: then ended at deletion. */
  restore(userId: ID, sessionId: ID): Session {
    const now = this.now();
    return this.store.write((tx) => {
      const s = tx.get('sessions', sessionId);
      if (!s || s.userId !== userId || s.deletedAt === null) throw timerErrors.notFound();
      const next: Session = { ...s, deletedAt: null, updatedAt: now };
      if (s.endAt === null && runningIn(tx, userId)) {
        next.endAt = Math.max(s.deletedAt, s.startAt);
        next.endReason = 'manual';
      }
      tx.put('sessions', next);
      return next;
    });
  }

  /** Sessions whose note contains every word of the query as a word prefix, ignoring case and accents. Newest first. */
  search(userId: ID, query: string, limit = SEARCH_LIMIT): SessionDetails[] {
    const words = tokenize(query);
    if (words.length === 0) return [];
    return this.store.read((tx) => live(tx.all('sessions'))
      .filter((s) => {
        if (s.userId !== userId || !s.note) return false;
        const noteWords = tokenize(s.note);
        return words.every((w) => noteWords.some((n) => n.startsWith(w)));
      })
      .sort((a, b) => b.startAt - a.startAt || b.createdAt - a.createdAt).slice(0, limit).map((s) => detailsIn(tx, s)));
  }
}

export function tokenize(text: string): string[] {
  return text.normalize('NFD').replace(/\p{M}/gu, '').toLowerCase().split(/[^\p{L}\p{N}]+/u).filter(Boolean);
}

function liveSession(tx: Tx, userId: ID, id: ID): Session {
  const s = tx.get('sessions', id);
  if (!s || s.deletedAt || s.userId !== userId) throw timerErrors.notFound();
  return s;
}

function checkTimes(running: boolean, edit: SessionEdit, now: number) {
  if (edit.startAt > now) throw editErrors.startInFuture();
  if (running) {
    if (edit.endAt !== null) throw editErrors.runningEnd();
    return;
  }
  if (edit.endAt === null) throw editErrors.missingEnd();
  if (edit.endAt < edit.startAt) throw editErrors.endBeforeStart();
  if (edit.endAt > now) throw editErrors.endInFuture();
}

function checkChoices(tx: Tx, userId: ID, s: Session, edit: SessionEdit) {
  if (edit.categoryId !== s.categoryId && !activeCategory(tx, userId, edit.categoryId)) throw timerErrors.category();
  const same = edit.categoryId === s.categoryId;
  if (edit.subjectId && !(same && edit.subjectId === s.subjectId) && !activeSub(tx, userId, edit.categoryId, edit.subjectId, 'subject')) {
    throw timerErrors.subject();
  }
  if (edit.activityId && !(same && edit.activityId === s.activityId) && !activeSub(tx, userId, edit.categoryId, edit.activityId, 'activity')) {
    throw timerErrors.activity();
  }
}
