import { uuid, type Store, type Tx } from './store';
import { live } from './users';
import {
  AppError, MAX_NOTE_LENGTH, checkInDueAt, checkInIntervalOf, nextCheckInAt, type Category, type ID, type Session, type Subcategory,
} from './types';

export interface StartRequest { categoryId: ID; subjectId?: ID | null; activityId?: ID | null }

export interface SessionDetails {
  session: Session;
  categoryName: string;
  color: string;
  icon: string | null;
  subjectName: string | null;
  activityName: string | null;
  /** "Study · Calculus · Lecture" */
  title: string;
}

/** What the check-in prompt should show for a running session right now. */
export type CheckInState =
  | { kind: 'none'; nextAt: number }
  /** A check-in is due and its answer window (one interval) is still open. */
  | { kind: 'due'; number: number; dueAt: number }
  /** Check-ins fell due while the page was closed, so nobody could answer them: ask what happened. */
  | { kind: 'missed'; number: number; dueAt: number };

export const timerErrors = {
  alreadyRunning: () => new AppError('sessionAlreadyRunning', 'A timer is already running.'),
  notRunning: () => new AppError('notRunning', 'No timer is running.'),
  category: () => new AppError('categoryUnavailable', "That category isn't available any more."),
  subject: () => new AppError('invalidSubject', "That subject isn't available any more. Pick another one."),
  activity: () => new AppError('invalidActivity', "That activity isn't available any more. Pick another one."),
  notFound: () => new AppError('sessionNotFound', 'That session no longer exists.'),
  noteTooLong: () => new AppError('noteTooLong', `Notes can be at most ${MAX_NOTE_LENGTH} characters.`),
  endTime: () => new AppError('invalidEndTime', 'The end time must be after the start and not in the future.'),
};

/**
 * Start, stop, switch, notes and check-ins. Only one session runs per profile; starting another while one runs
 * throws `sessionAlreadyRunning` so the screen can ask first, and `stopAndStart` does both in one write.
 *
 * Check-ins (website rules): check-in n is due at start + n * interval. If it was shown to the user and stays
 * unanswered for one interval after it was shown (and after it was due), the session ends at its due time. A
 * check-in that fell due while the page was closed was never shown, so it never ends anything by itself: the page
 * asks "Still going?" when the user comes back, and from then on the normal rule applies.
 */
export class Timer {
  constructor(private store: Store, private now: () => number) {}

  running(userId: ID): Session | undefined {
    return this.store.read((tx) => runningIn(tx, userId));
  }

  allRunning(): Session[] {
    return this.store.read((tx) => live(tx.all('sessions')).filter((s) => s.endAt === null));
  }

  details(session: Session): SessionDetails {
    return this.store.read((tx) => detailsIn(tx, session));
  }

  recent(userId: ID, limit = 20): SessionDetails[] {
    return this.store.read((tx) => live(tx.all('sessions')).filter((s) => s.userId === userId)
      .sort((a, b) => b.startAt - a.startAt || b.createdAt - a.createdAt).slice(0, limit).map((s) => detailsIn(tx, s)));
  }

  /** The subject and activity of the last session in this category, if they are still active. */
  lastChoices(userId: ID, categoryId: ID): StartRequest {
    return this.store.read((tx) => {
      const last = live(tx.all('sessions')).filter((s) => s.userId === userId && s.categoryId === categoryId)
        .sort((a, b) => b.startAt - a.startAt || b.createdAt - a.createdAt)[0];
      const ok = (id: ID | null, kind: 'subject' | 'activity') => (id && activeSub(tx, userId, categoryId, id, kind) ? id : null);
      return { categoryId, subjectId: last ? ok(last.subjectId, 'subject') : null, activityId: last ? ok(last.activityId, 'activity') : null };
    });
  }

  start(userId: ID, req: StartRequest): Session {
    const now = this.now();
    return this.store.write((tx) => {
      validate(tx, userId, req);
      if (runningIn(tx, userId)) throw timerErrors.alreadyRunning();
      return insert(tx, userId, req, now);
    });
  }

  /** Ends the running session (if any) at now and starts the new one, all or nothing. */
  stopAndStart(userId: ID, req: StartRequest): { stopped: Session | null; started: Session } {
    const now = this.now();
    return this.store.write((tx) => {
      validate(tx, userId, req);
      const current = runningIn(tx, userId);
      const stopped = current ? end(tx, current, now, 'manual', now) : null;
      return { stopped, started: insert(tx, userId, req, now) };
    });
  }

  stop(userId: ID): Session {
    const now = this.now();
    return this.store.write((tx) => {
      const current = runningIn(tx, userId);
      if (!current) throw timerErrors.notRunning();
      return end(tx, current, now, 'manual', now);
    });
  }

  /** Stop from a check-in (by session id); undefined if it isn't running any more. */
  stopSession(sessionId: ID): Session | undefined {
    const now = this.now();
    return this.store.write((tx) => {
      const s = tx.get('sessions', sessionId);
      if (!s || s.deletedAt || s.endAt !== null) return undefined;
      return end(tx, s, now, 'manual', now);
    });
  }

  /** Ends a running session at an earlier moment ("I stopped earlier"). */
  stopAt(userId: ID, sessionId: ID, endAt: number): Session {
    const now = this.now();
    return this.store.write((tx) => {
      const s = owned(tx, userId, sessionId);
      if (s.endAt !== null) throw timerErrors.notRunning();
      if (endAt < s.startAt || endAt > now) throw timerErrors.endTime();
      return end(tx, s, endAt, 'manual', now);
    });
  }

  /** Corrects the end of a finished session (the auto-end banner's "Edit end time"). */
  setEndTime(userId: ID, sessionId: ID, endAt: number): Session {
    const now = this.now();
    return this.store.write((tx) => {
      const s = owned(tx, userId, sessionId);
      if (s.endAt === null || endAt < s.startAt || endAt > now) throw timerErrors.endTime();
      if (s.endAt === endAt) return s;
      const next = { ...s, endAt, updatedAt: now };
      tx.put('sessions', next);
      return next;
    });
  }

  setNote(userId: ID, sessionId: ID, note: string | null): Session {
    const clean = cleanNote(note);
    const now = this.now();
    return this.store.write((tx) => {
      const s = owned(tx, userId, sessionId);
      if (s.note === clean) return s;
      const next = { ...s, note: clean, updatedAt: now };
      tx.put('sessions', next);
      return next;
    });
  }

  // MARK: Check-ins

  checkInState(session: Session, now = this.now()): CheckInState {
    const n = session.checkInsAnswered + 1;
    const dueAt = nextCheckInAt(session);
    if (session.endAt !== null || dueAt > now) return { kind: 'none', nextAt: dueAt };
    const shown = session.checkInsShown >= n;
    // Missed: it fell due while the page was closed (not shown in time, or only shown on coming back).
    const late = shown ? (session.checkInShownAt ?? dueAt) > dueAt + session.checkInInterval : now > dueAt + session.checkInInterval;
    if (late) return { kind: 'missed', number: n, dueAt };
    return { kind: 'due', number: n, dueAt };
  }

  /** Records that check-in `number` is on screen (or was sent as a notification). */
  markShown(sessionId: ID, number: number): void {
    const now = this.now();
    this.store.write((tx) => {
      const s = tx.get('sessions', sessionId);
      if (!s || s.deletedAt || s.endAt !== null || s.checkInsShown >= number) return;
      tx.put('sessions', { ...s, checkInsShown: number, checkInShownAt: now, updatedAt: now });
    });
  }

  /**
   * "Still going": answers every check-in that is due by now. Returns the session, or undefined if it had already
   * ended (for example it auto-ended in another tab).
   */
  answerCheckIn(sessionId: ID): Session | undefined {
    const now = this.now();
    return this.store.write((tx) => {
      const s = tx.get('sessions', sessionId);
      if (!s || s.deletedAt || s.endAt !== null) return undefined;
      if (unansweredExpired(s, now)) return end(tx, s, nextCheckInAt(s), 'unanswered_check_in', now);
      const due = Math.floor((now - s.startAt) / s.checkInInterval);
      if (due <= s.checkInsAnswered) return s;
      const next = { ...s, checkInsAnswered: due, checkInsShown: Math.max(s.checkInsShown, due), updatedAt: now };
      tx.put('sessions', next);
      return next;
    });
  }

  /** Applies the unanswered rule to every running session. Returns the ones it ended. */
  reconcileAll(): Session[] {
    const now = this.now();
    if (!this.allRunning().some((s) => unansweredExpired(s, now))) return [];
    return this.store.write((tx) => live(tx.all('sessions'))
      .filter((s) => s.endAt === null && unansweredExpired(s, now))
      .map((s) => end(tx, s, nextCheckInAt(s), 'unanswered_check_in', now)));
  }
}

/** A shown check-in whose answer window has passed. */
export function unansweredExpired(s: Session, now: number): boolean {
  const n = s.checkInsAnswered + 1;
  if (s.endAt !== null || s.checkInsShown < n) return false;
  const due = checkInDueAt(s, n);
  const windowStart = Math.max(due, s.checkInShownAt ?? due);
  return now > windowStart + s.checkInInterval;
}

export function cleanNote(note: string | null | undefined): string | null {
  const t = note?.trim();
  if (!t) return null;
  if ([...t].length > MAX_NOTE_LENGTH) throw timerErrors.noteTooLong();
  return t;
}

export function runningIn(tx: Tx, userId: ID): Session | undefined {
  return live(tx.all('sessions')).find((s) => s.userId === userId && s.endAt === null);
}

export function detailsIn(tx: Tx, session: Session): SessionDetails {
  const cat = tx.get('categories', session.categoryId) as Category | undefined;
  const name = (id: ID | null) => (id ? (tx.get('subcategories', id) as Subcategory | undefined)?.name ?? null : null);
  const subjectName = name(session.subjectId);
  const activityName = name(session.activityId);
  const categoryName = cat?.name ?? 'Unknown';
  return {
    session, categoryName, color: cat?.color ?? '#808080', icon: cat?.icon ?? null, subjectName, activityName,
    title: [categoryName, subjectName, activityName].filter(Boolean).join(' · '),
  };
}

export function activeSub(tx: Tx, userId: ID, categoryId: ID, id: ID, kind: 'subject' | 'activity'): boolean {
  const s = tx.get('subcategories', id);
  return !!s && !s.deletedAt && !s.archivedAt && s.userId === userId && s.categoryId === categoryId && s.kind === kind;
}

export function activeCategory(tx: Tx, userId: ID, id: ID): boolean {
  const c = tx.get('categories', id);
  return !!c && !c.deletedAt && !c.archivedAt && c.userId === userId;
}

function validate(tx: Tx, userId: ID, req: StartRequest) {
  if (!activeCategory(tx, userId, req.categoryId)) throw timerErrors.category();
  if (req.subjectId && !activeSub(tx, userId, req.categoryId, req.subjectId, 'subject')) throw timerErrors.subject();
  if (req.activityId && !activeSub(tx, userId, req.categoryId, req.activityId, 'activity')) throw timerErrors.activity();
}

function insert(tx: Tx, userId: ID, req: StartRequest, now: number): Session {
  const user = tx.get('users', userId);
  const s: Session = {
    id: uuid(), userId, categoryId: req.categoryId, subjectId: req.subjectId ?? null, activityId: req.activityId ?? null,
    startAt: now, endAt: null, endReason: null, checkInInterval: checkInIntervalOf(user?.settings ?? {}),
    checkInsAnswered: 0, checkInsShown: 0, checkInShownAt: null, note: null, createdAt: now, updatedAt: now, deletedAt: null,
  };
  tx.put('sessions', s);
  return s;
}

function end(tx: Tx, s: Session, at: number, reason: Session['endReason'], now: number): Session {
  const next = { ...s, endAt: Math.max(at, s.startAt), endReason: reason, updatedAt: now };
  tx.put('sessions', next);
  return next;
}

function owned(tx: Tx, userId: ID, id: ID): Session {
  const s = tx.get('sessions', id);
  if (!s || s.deletedAt || s.userId !== userId) throw timerErrors.notFound();
  return s;
}
