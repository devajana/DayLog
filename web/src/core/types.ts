/** Every id is a UUID string, so a future sync server needs no re-keying. Times are UTC epoch seconds. */
export type ID = string;

export interface Row {
  id: ID;
  createdAt: number;
  /** Bumped on every change (sync will rely on it later). */
  updatedAt: number;
  /** Soft delete: rows are never removed. */
  deletedAt: number | null;
}

export interface UserSettings {
  /** 1 = Sunday ... 7 = Saturday. Missing = Monday (2). */
  weekStartsOn?: number;
  /** Minutes between check-ins for new timers: 15, 30, 45 or 60. Missing = 30. */
  checkInMinutes?: number;
  /** "Add your first subject" card was dismissed with Not now. */
  firstSubjectPromptDismissed?: boolean;
}

export interface User extends Row {
  name: string;
  settings: UserSettings;
}

export interface Category extends Row {
  userId: ID;
  name: string;
  /** Hex, e.g. "#3340C4". */
  color: string;
  /** An emoji shown next to the name. */
  icon: string | null;
  sortOrder: number;
  archivedAt: number | null;
}

export type SubcategoryKind = 'subject' | 'activity';

export interface Subcategory extends Row {
  userId: ID;
  categoryId: ID;
  kind: SubcategoryKind;
  name: string;
  sortOrder: number;
  archivedAt: number | null;
}

export type EndReason = 'manual' | 'unanswered_check_in';

export interface Session extends Row {
  userId: ID;
  categoryId: ID;
  subjectId: ID | null;
  activityId: ID | null;
  startAt: number;
  /** null while running. */
  endAt: number | null;
  /** Set if and only if endAt is set. */
  endReason: EndReason | null;
  /** Seconds between check-ins, stored per session so a settings change never rewrites history. */
  checkInInterval: number;
  checkInsAnswered: number;
  /**
   * Highest check-in number that was actually put in front of the user (in the page, or as a browser
   * notification). A website can't notify while it is closed, so only a check-in that was shown can auto-end
   * the session.
   */
  checkInsShown: number;
  /** When check-in number `checkInsShown` was put in front of the user. */
  checkInShownAt: number | null;
  note: string | null;
}

export type GoalMetric = 'minutes' | 'sessions';
export type GoalPeriod = 'daily' | 'weekly' | 'monthly';
export type GoalStatus = 'active' | 'paused' | 'archived';

export interface Goal extends Row {
  /** Every version of one goal shares it. */
  seriesId: ID;
  userId: ID;
  categoryId: ID;
  activityId: ID | null;
  subjectId: ID | null;
  metric: GoalMetric;
  /** Minutes, or a count of sessions. */
  target: number;
  period: GoalPeriod;
  repeats: boolean;
  /** Start of the first period. */
  startAt: number;
  /** One-off goals only (exclusive). */
  endAt: number | null;
  effectiveFrom: number;
  /** null = the current version. */
  effectiveTo: number | null;
  status: GoalStatus;
  minSessionSeconds: number;
}

export interface Tables {
  users: User;
  categories: Category;
  subcategories: Subcategory;
  sessions: Session;
  goals: Goal;
}
export type TableName = keyof Tables;
export const TABLES: TableName[] = ['users', 'categories', 'subcategories', 'sessions', 'goals'];

export const DEFAULT_CHECK_IN_INTERVAL = 1800;
export const DEFAULT_WEEK_START = 2;
export const ALLOWED_CHECK_IN_MINUTES = [15, 30, 45, 60];
export const MAX_NAME_LENGTH = 40;
export const MAX_NOTE_LENGTH = 2000;
export const DEFAULT_MIN_SESSION_SECONDS = 600;

/** A user-facing error: `message` is shown as is. */
export class AppError extends Error {
  constructor(public code: string, message: string) {
    super(message);
    this.name = 'AppError';
  }
}

export function weekStartOf(settings: UserSettings): number {
  const d = settings.weekStartsOn;
  return d !== undefined && Number.isInteger(d) && d >= 1 && d <= 7 ? d : DEFAULT_WEEK_START;
}

export function checkInIntervalOf(settings: UserSettings): number {
  const m = settings.checkInMinutes;
  return m !== undefined && ALLOWED_CHECK_IN_MINUTES.includes(m) ? m * 60 : DEFAULT_CHECK_IN_INTERVAL;
}

export const isRunning = (s: Session) => s.endAt === null;
export const duration = (s: Session, now: number) => (s.endAt ?? now) - s.startAt;
export const checkInDueAt = (s: Session, n: number) => s.startAt + n * s.checkInInterval;
export const nextCheckInAt = (s: Session) => checkInDueAt(s, s.checkInsAnswered + 1);
