import { clock } from './format';
import { hhmm, isoDate } from './dates';
import type { Store } from './store';
import { detailsIn } from './timer';
import { live } from './users';
import type { ID, Session } from './types';

export const CSV_HEADER = ['Date', 'Start', 'End', 'Minutes', 'Duration', 'Category', 'Subject', 'Activity', 'Note', 'Ended by', 'Session ID'];

/** RFC 4180: fields with commas, quotes or line breaks are quoted, quotes doubled. */
export function escapeField(f: string): string {
  return /[",\n\r]/.test(f) ? `"${f.replace(/"/g, '""')}"` : f;
}

/** Text a spreadsheet would run as a formula gets a leading apostrophe. */
export function safe(text: string): string {
  return /^[=+\-@\t\r]/.test(text) ? `'${text}` : text;
}

const endedBy = (s: Session) => (s.endReason === null ? 'running' : s.endReason === 'manual' ? 'stopped' : 'unanswered check-in');

/** One profile's sessions, oldest first, local times. Deleted sessions are left out; a running one has no End. */
export function sessionsCsv(store: Store, userId: ID, now: number): string {
  const rows = store.read((tx) => live(tx.all('sessions')).filter((s) => s.userId === userId)
    .sort((a, b) => a.startAt - b.startAt || a.createdAt - b.createdAt)
    .map((s) => {
      const d = detailsIn(tx, s);
      const secs = Math.max(0, (s.endAt ?? now) - s.startAt);
      const end = s.endAt === null ? '' : isoDate(s.endAt) === isoDate(s.startAt) ? hhmm(s.endAt) : `${isoDate(s.endAt)} ${hhmm(s.endAt)}`;
      return [isoDate(s.startAt), hhmm(s.startAt), end, String(Math.floor(secs / 60)), clock(secs), safe(d.categoryName),
        safe(d.subjectName ?? ''), safe(d.activityName ?? ''), safe(s.note ?? ''), endedBy(s), s.id];
    }));
  return [CSV_HEADER, ...rows].map((r) => r.map(escapeField).join(',')).join('\r\n') + '\r\n';
}

/** "DayLog-Prak-2026-12-21.csv" */
export function csvFileName(name: string, now: number): string {
  const cleaned = [...name].map((c) => (/[\p{L}\p{N}]/u.test(c) ? c : '-')).join('').replace(/^-+|-+$/g, '');
  return `DayLog-${cleaned || 'profile'}-${isoDate(now)}.csv`;
}
