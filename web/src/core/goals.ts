import { dayRange, monthRange, shortDate, weekRange, WEEKDAYS, type Range } from './dates';
import { short } from './format';
import { uuid, type Store, type Tx } from './store';
import { live } from './users';
import {
  AppError, DEFAULT_MIN_SESSION_SECONDS, weekStartOf, type Goal, type GoalMetric, type GoalPeriod, type GoalStatus, type ID, type Session,
} from './types';

export const MAX_SESSIONS = 100;
export const PERIOD_NOUN: Record<GoalPeriod, string> = { daily: 'day', weekly: 'week', monthly: 'month' };
export const MAX_MINUTES: Record<GoalPeriod, number> = { daily: 1440, weekly: 7 * 1440, monthly: 31 * 1440 };

export interface GoalDraft {
  categoryId: ID;
  activityId: ID | null;
  subjectId: ID | null;
  metric: GoalMetric;
  target: number;
  period: GoalPeriod;
  repeats: boolean;
  /** One-off goals: the end (exclusive). */
  endAt: number | null;
}

export const maxTarget = (d: Pick<GoalDraft, 'metric' | 'period'>) => (d.metric === 'minutes' ? MAX_MINUTES[d.period] : MAX_SESSIONS);

export interface GoalProgress { goal: Goal; window: Range; value: number; target: number; isMet: boolean; fraction: number }
export interface GoalImpact { goal: Goal; name: string; color: string; progress: GoalProgress; added: number; title: string }

const errors = {
  notFound: () => new AppError('notFound', 'That goal no longer exists.'),
  category: () => new AppError('categoryUnavailable', 'Pick an activity for this goal.'),
  sub: () => new AppError('subcategoryUnavailable', 'That sub-category is no longer available.'),
  both: () => new AppError('bothSubcategories', 'Pick one sub-category, or Any.'),
  target: (max: number) => new AppError('invalidTarget', `Pick a target between 1 and ${max}.`),
  endRequired: () => new AppError('endDateRequired', 'Pick when this one-off goal ends.'),
  endPast: () => new AppError('endDateInPast', 'Pick an end date after today.'),
};

export function periodRange(period: GoalPeriod, t: number, weekStartsOn: number): Range {
  return period === 'daily' ? dayRange(t) : period === 'weekly' ? weekRange(t, weekStartsOn) : monthRange(t);
}

/** The goal's period containing `t`, cut at a one-off goal's end; null outside the goal. */
export function goalWindow(goal: Goal, t: number, weekStartsOn: number): Range | null {
  if (t < goal.startAt || t >= (goal.endAt ?? Infinity)) return null;
  const r = periodRange(goal.period, t, weekStartsOn);
  return { start: Math.max(r.start, goal.startAt), end: Math.min(r.end, goal.endAt ?? Infinity) };
}

export const targetValue = (g: Goal) => (g.metric === 'minutes' ? g.target * 60 : g.target);
export const hasEnded = (g: Goal, now: number) => g.endAt !== null && now >= g.endAt;
export function counts(g: Goal, s: Pick<Session, 'categoryId' | 'subjectId' | 'activityId'>): boolean {
  return s.categoryId === g.categoryId && (!g.activityId || g.activityId === s.activityId) && (!g.subjectId || g.subjectId === s.subjectId);
}

/** Seconds inside the window (time goals), or 1 if it counts as a session there. */
export function contribution(s: Session, g: Goal, w: Range, now: number): number {
  if (s.deletedAt || !counts(g, s)) return 0;
  if (g.metric === 'minutes') {
    const end = Math.max(s.endAt ?? now, s.startAt);
    return Math.max(0, Math.min(end, w.end) - Math.max(s.startAt, w.start));
  }
  const inWindow = s.startAt >= w.start && s.startAt < w.end;
  return inWindow && (s.endAt ?? now) - s.startAt >= g.minSessionSeconds ? 1 : 0;
}

/**
 * Goals: create, version, pause, archive, delete, and measure. Time goals add up seconds in the period; session
 * goals count sessions that start in it and last at least 10 minutes. A new goal starts at the start of the
 * current period. Changing what is measured makes a new version from now; past periods keep their old target.
 */
export class Goals {
  constructor(private store: Store, private now: () => number) {}

  create(userId: ID, d: GoalDraft): Goal {
    const now = this.now();
    return this.store.write((tx) => {
      validate(tx, userId, d, now);
      const start = periodRange(d.period, now, weekStart(tx, userId)).start;
      const id = uuid();
      const g: Goal = {
        id, seriesId: id, userId, categoryId: d.categoryId, activityId: d.activityId, subjectId: d.subjectId, metric: d.metric,
        target: d.target, period: d.period, repeats: d.repeats, startAt: start, endAt: d.repeats ? null : d.endAt,
        effectiveFrom: start, effectiveTo: null, status: 'active', minSessionSeconds: DEFAULT_MIN_SESSION_SECONDS,
        createdAt: now, updatedAt: now, deletedAt: null,
      };
      tx.put('goals', g);
      return g;
    });
  }

  update(userId: ID, seriesId: ID, d: GoalDraft): Goal {
    const now = this.now();
    return this.store.write((tx) => {
      const cur = current(tx, userId, seriesId);
      validate(tx, userId, d, now, !d.repeats && d.endAt === cur.endAt);
      const changed = cur.categoryId !== d.categoryId || cur.activityId !== d.activityId || cur.subjectId !== d.subjectId
        || cur.metric !== d.metric || cur.target !== d.target || cur.period !== d.period;
      const endAt = d.repeats ? null : d.endAt;
      if (!changed) {
        if (cur.repeats === d.repeats && cur.endAt === endAt) return cur;
        const next = { ...cur, repeats: d.repeats, endAt, updatedAt: now };
        tx.put('goals', next);
        return next;
      }
      const periodStart = periodRange(d.period, now, weekStart(tx, userId)).start;
      const closedAt = Math.max(now, cur.effectiveFrom);
      tx.put('goals', { ...cur, effectiveTo: closedAt, updatedAt: now });
      const next: Goal = {
        ...cur, id: uuid(), categoryId: d.categoryId, activityId: d.activityId, subjectId: d.subjectId, metric: d.metric,
        target: d.target, period: d.period, repeats: d.repeats, startAt: Math.min(cur.startAt, periodStart), endAt,
        effectiveFrom: closedAt, effectiveTo: null, createdAt: now, updatedAt: now,
      };
      tx.put('goals', next);
      return next;
    });
  }

  setStatus(userId: ID, seriesId: ID, status: GoalStatus): Goal {
    const now = this.now();
    return this.store.write((tx) => {
      const g = current(tx, userId, seriesId);
      if (g.status === status) return g;
      const next = { ...g, status, updatedAt: now };
      tx.put('goals', next);
      return next;
    });
  }

  remove(userId: ID, seriesId: ID): void {
    const now = this.now();
    this.store.write((tx) => {
      current(tx, userId, seriesId);
      for (const g of live(tx.all('goals'))) if (g.seriesId === seriesId && g.userId === userId) tx.put('goals', { ...g, deletedAt: now, updatedAt: now });
    });
  }

  /** Current versions, oldest first. */
  list(userId: ID): Goal[] {
    return this.store.read((tx) => live(tx.all('goals')).filter((g) => g.userId === userId && g.effectiveTo === null)
      .sort((a, b) => a.createdAt - b.createdAt || a.id.localeCompare(b.id)));
  }

  versions(userId: ID, seriesId: ID): Goal[] {
    return this.store.read((tx) => versionsIn(tx, userId, seriesId));
  }

  progress(goal: Goal, at?: number): GoalProgress {
    const now = this.now();
    return this.store.read((tx) => progressIn(tx, goal, at ?? now, now, weekStart(tx, goal.userId)));
  }

  /** The last `count` finished periods before the current one, oldest first, each judged by the version then in effect. */
  history(goal: Goal, count = 4): GoalProgress[] {
    const now = this.now();
    return this.store.read((tx) => {
      const ws = weekStart(tx, goal.userId);
      const versions = versionsIn(tx, goal.userId, goal.seriesId);
      const cur = periodRange(goal.period, anchor(goal, now), ws);
      const out: GoalProgress[] = [];
      let cursor = cur.start;
      while (out.length < count && cursor - 1 >= goal.startAt) {
        const t = cursor - 1;
        const version = [...versions].reverse().find((v) => v.effectiveFrom <= t) ?? versions[0] ?? goal;
        if (t < version.startAt) break;
        const p = progressIn(tx, version, t, now, ws);
        if (p.window.start >= cursor) break;
        out.push(p);
        cursor = p.window.start;
      }
      return out.reverse();
    });
  }

  /** Active, unfinished goals that a session with these choices counts toward, with progress (and what `session` added). */
  impacts(userId: ID, choice: Pick<Session, 'categoryId' | 'subjectId' | 'activityId'>, session?: Session): GoalImpact[] {
    const now = this.now();
    return this.store.read((tx) => {
      const ws = weekStart(tx, userId);
      return live(tx.all('goals'))
        .filter((g) => g.userId === userId && g.effectiveTo === null && g.status === 'active' && !hasEnded(g, now) && counts(g, choice))
        .sort((a, b) => a.createdAt - b.createdAt)
        .map((g) => {
          const progress = progressIn(tx, g, now, now, ws);
          const n = nameIn(tx, g);
          return { goal: g, ...n, progress, added: session ? contribution(session, g, progress.window, now) : 0, title: title(g, n.name) };
        });
    });
  }

  name(goal: Goal): { name: string; color: string } {
    return this.store.read((tx) => nameIn(tx, goal));
  }
}

export function anchor(g: Goal, now: number): number {
  return g.endAt !== null && now >= g.endAt ? g.endAt - 1 : Math.max(now, g.startAt);
}

function progressIn(tx: Tx, goal: Goal, t: number, now: number, ws: number): GoalProgress {
  const window = goalWindow(goal, anchor(goal, t), ws) ?? { start: goal.startAt, end: goal.startAt };
  const value = live(tx.all('sessions'))
    .filter((s) => s.userId === goal.userId && s.startAt < window.end && (s.endAt ?? Math.max(now, window.start)) > window.start)
    .reduce((n, s) => n + contribution(s, goal, window, now), 0);
  const target = targetValue(goal);
  return { goal, window, value, target, isMet: value >= target, fraction: target > 0 ? Math.min(value / target, 1) : 0 };
}

function versionsIn(tx: Tx, userId: ID, seriesId: ID): Goal[] {
  return live(tx.all('goals')).filter((g) => g.userId === userId && g.seriesId === seriesId)
    .sort((a, b) => a.effectiveFrom - b.effectiveFrom || a.createdAt - b.createdAt)
    .filter((g) => g.effectiveTo === null || g.effectiveTo > g.effectiveFrom);
}

function current(tx: Tx, userId: ID, seriesId: ID): Goal {
  const g = live(tx.all('goals')).find((x) => x.userId === userId && x.seriesId === seriesId && x.effectiveTo === null);
  if (!g) throw errors.notFound();
  return g;
}

function weekStart(tx: Tx, userId: ID): number {
  return weekStartOf(tx.get('users', userId)?.settings ?? {});
}

function nameIn(tx: Tx, g: Goal) {
  const cat = tx.get('categories', g.categoryId);
  const subId = g.subjectId ?? g.activityId;
  const sub = subId ? tx.get('subcategories', subId) : undefined;
  return { name: sub?.name ?? cat?.name ?? 'Unknown', color: cat?.color ?? '#808080' };
}

function validate(tx: Tx, userId: ID, d: GoalDraft, now: number, allowPastEnd = false) {
  const cat = tx.get('categories', d.categoryId);
  if (!cat || cat.deletedAt || cat.archivedAt || cat.userId !== userId) throw errors.category();
  if (d.activityId && d.subjectId) throw errors.both();
  for (const [id, kind] of [[d.activityId, 'activity'], [d.subjectId, 'subject']] as const) {
    if (!id) continue;
    const s = tx.get('subcategories', id);
    if (!s || s.deletedAt || s.archivedAt || s.userId !== userId || s.categoryId !== d.categoryId || s.kind !== kind) throw errors.sub();
  }
  const max = maxTarget(d);
  if (!Number.isInteger(d.target) || d.target < 1 || d.target > max) throw errors.target(max);
  if (!d.repeats) {
    if (d.endAt === null) throw errors.endRequired();
    if (!allowPastEnd && d.endAt <= now) throw errors.endPast();
  }
}

// MARK: Wording

const hours = (minutes: number) => {
  const h = minutes / 60;
  return Number.isInteger(h) ? String(h) : String(Math.round(h * 10) / 10);
};

/** "10 h", "45 min" */
export const shortTarget = (minutes: number) => (minutes < 60 ? `${minutes} min` : `${hours(minutes)} h`);

/** "10 hours", "1 hour", "45 minutes", "4 sessions" */
export function amount(metric: GoalMetric, target: number): string {
  if (metric === 'sessions') return target === 1 ? '1 session' : `${target} sessions`;
  if (target < 60) return target === 1 ? '1 minute' : `${target} minutes`;
  return `${hours(target)} ${target === 60 ? 'hour' : 'hours'}`;
}

/** "10 h a week" */
export const targetText = (g: Goal) => `${g.metric === 'minutes' ? shortTarget(g.target) : amount('sessions', g.target)} a ${PERIOD_NOUN[g.period]}`;
/** "Study, 10 h a week" */
export const title = (g: Goal, name: string) => `${name}, ${targetText(g)}`;

/** "7h 2m of 10h" or "3 of 4 sessions" */
export function progressText(p: GoalProgress): string {
  return p.goal.metric === 'minutes' ? `${short(p.value)} of ${short(p.target)}` : `${p.value} of ${amount('sessions', p.target)}`;
}

/** "Repeats weekly" or "Until Feb 10" */
export const schedule = (g: Goal) => (!g.repeats && g.endAt !== null ? `Until ${shortDate(g.endAt - 1)}` : `Repeats ${g.period}`);

export function periodsLeft(g: Goal, now: number, ws: number): number {
  if (g.endAt === null || now >= g.endAt) return 0;
  let n = 0;
  for (let t = Math.max(now, g.startAt); t < g.endAt; t = periodRange(g.period, t, ws).end) n++;
  return n;
}

/** "Hit 3 of last 4 weeks", "First week", "One-off goal, 8 weeks left", "Ended Feb 10" */
export function footnote(g: Goal, history: GoalProgress[], now: number, ws: number): string {
  const noun = PERIOD_NOUN[g.period];
  if (!g.repeats && g.endAt !== null) {
    if (now >= g.endAt) return `Ended ${shortDate(g.endAt - 1)}`;
    const left = periodsLeft(g, now, ws);
    return `One-off goal, ${left} ${noun}${left === 1 ? '' : 's'} left`;
  }
  if (history.length === 0) return `First ${noun}`;
  const hits = history.filter((h) => h.isMet).length;
  return `Hit ${hits} of ${history.length === 1 ? `last ${noun}` : `last ${history.length} ${noun}s`}`;
}

/** "Study 10 hours every week", "Lecture 4 sessions a day until Feb 10" */
export function sentence(name: string, d: GoalDraft): string {
  const a = amount(d.metric, d.target);
  if (d.repeats) return `${name} ${a} every ${PERIOD_NOUN[d.period]}`;
  return `${name} ${a} a ${PERIOD_NOUN[d.period]}${d.endAt !== null ? ` until ${shortDate(d.endAt - 1)}` : ''}`;
}

/** "+42m, now 7h 2m of 10h", "+1 session, now 3 of 4 sessions", "Under 10 min, so not counted as a session" */
export function impactText(i: GoalImpact): string {
  const now = progressText(i.progress);
  if (i.goal.metric === 'minutes') return `+${short(i.added)}, now ${now}`;
  return i.added > 0 ? `+1 session, now ${now}` : `Under ${i.goal.minSessionSeconds / 60} min, so not counted as a session`;
}

/** "Weeks run Monday to Sunday." */
export function weekNote(ws: number): string {
  const first = ws >= 1 && ws <= 7 ? ws - 1 : 1;
  return `Weeks run ${WEEKDAYS[first]} to ${WEEKDAYS[(first + 6) % 7]}.`;
}
