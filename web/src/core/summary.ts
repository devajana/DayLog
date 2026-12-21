import { dayRange, daysIn, monthRange, weekRange, type Range } from './dates';
import type { Store, Tx } from './store';
import { detailsIn, type SessionDetails } from './timer';
import { live } from './users';
import type { ID, Session } from './types';

export interface BreakdownItem { id: ID | null; name: string; seconds: number }

export interface CategoryTotal {
  categoryId: ID;
  name: string;
  color: string;
  icon: string | null;
  sortOrder: number;
  seconds: number;
  sessionCount: number;
  /** Empty when no session in the category had a subject. */
  subjects: BreakdownItem[];
  activities: BreakdownItem[];
}

export interface DaySummary extends Range {
  total: number;
  categories: CategoryTotal[];
  /** Sessions overlapping the day, newest first. */
  sessions: SessionDetails[];
}

export interface PeriodSummary extends Range {
  days: DaySummary[];
  total: number;
  categories: CategoryTotal[];
  /** The day with the most time (earliest on a tie); null if nothing was logged. */
  bestDay: DaySummary | null;
}

/** Seconds of the session inside the range; a running session counts up to now. */
export function clampedSeconds(s: Session, r: Range, now: number): number {
  const end = Math.max(s.endAt ?? now, s.startAt);
  return Math.max(0, Math.min(end, r.end) - Math.max(s.startAt, r.start));
}

/**
 * Totals for days, weeks and months. Sessions are clamped to the period, so one crossing midnight is split
 * between the two days without being stored twice.
 */
export class Summary {
  constructor(private store: Store, private now: () => number) {}

  day(userId: ID, t: number): DaySummary {
    const now = this.now();
    return this.store.read((tx) => daySummary(tx, userId, dayRange(t), now));
  }

  week(userId: ID, t: number, weekStartsOn: number): PeriodSummary {
    return this.period(userId, weekRange(t, weekStartsOn));
  }

  month(userId: ID, t: number): PeriodSummary {
    return this.period(userId, monthRange(t));
  }

  period(userId: ID, range: Range): PeriodSummary {
    const now = this.now();
    return this.store.read((tx) => {
      const days = daysIn(range).map((start) => daySummary(tx, userId, dayRange(start), now));
      const all = sessionsIn(tx, userId, range, now);
      const categories = totals(tx, all, range, now);
      let bestDay: DaySummary | null = null;
      for (const d of days) if (d.total > 0 && (!bestDay || d.total > bestDay.total)) bestDay = d;
      return { ...range, days, total: categories.reduce((n, c) => n + c.seconds, 0), categories, bestDay };
    });
  }
}

function sessionsIn(tx: Tx, userId: ID, r: Range, now: number): Session[] {
  return live(tx.all('sessions')).filter((s) =>
    s.userId === userId && s.startAt < r.end && ((s.endAt ?? now) > r.start || (s.startAt >= r.start)));
}

function daySummary(tx: Tx, userId: ID, r: Range, now: number): DaySummary {
  const sessions = sessionsIn(tx, userId, r, now);
  const categories = totals(tx, sessions, r, now);
  return {
    ...r, categories, total: categories.reduce((n, c) => n + c.seconds, 0),
    sessions: sessions.sort((a, b) => b.startAt - a.startAt || b.createdAt - a.createdAt).map((s) => detailsIn(tx, s)),
  };
}

function totals(tx: Tx, sessions: Session[], r: Range, now: number): CategoryTotal[] {
  const byCat = new Map<ID, Session[]>();
  for (const s of sessions) byCat.set(s.categoryId, [...(byCat.get(s.categoryId) ?? []), s]);
  const out: CategoryTotal[] = [];
  for (const [categoryId, list] of byCat) {
    const cat = tx.get('categories', categoryId);
    const seconds = list.reduce((n, s) => n + clampedSeconds(s, r, now), 0);
    const breakdown = (key: 'subjectId' | 'activityId', none: string): BreakdownItem[] => {
      if (!list.some((s) => s[key])) return [];
      const m = new Map<ID | null, number>();
      for (const s of list) m.set(s[key], (m.get(s[key]) ?? 0) + clampedSeconds(s, r, now));
      return [...m].map(([id, secs]) => ({ id, name: id ? tx.get('subcategories', id)?.name ?? 'Unknown' : none, seconds: secs }))
        .sort((a, b) => b.seconds - a.seconds || a.name.localeCompare(b.name));
    };
    out.push({
      categoryId, name: cat?.name ?? 'Unknown', color: cat?.color ?? '#808080', icon: cat?.icon ?? null,
      sortOrder: cat?.sortOrder ?? 999, seconds, sessionCount: list.length,
      subjects: breakdown('subjectId', 'No subject'), activities: breakdown('activityId', 'No activity'),
    });
  }
  return out.sort((a, b) => a.sortOrder - b.sortOrder || a.name.localeCompare(b.name));
}
