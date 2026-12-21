/** Calendar math in the browser's local time zone. Days roll over at local midnight (23 or 25 hours on DST days). */
export interface Range { start: number; end: number }

const sec = (d: Date) => Math.floor(d.getTime() / 1000);
const date = (t: number) => new Date(t * 1000);

export function dayRange(t: number): Range {
  const d = date(t);
  return { start: sec(new Date(d.getFullYear(), d.getMonth(), d.getDate())), end: sec(new Date(d.getFullYear(), d.getMonth(), d.getDate() + 1)) };
}

/** Start of the day `offset` days after the day containing `t`. */
export function dayStart(offset: number, t: number): number {
  const d = date(t);
  return sec(new Date(d.getFullYear(), d.getMonth(), d.getDate() + offset));
}

/** The week containing `t`; `weekStartsOn` 1 = Sunday ... 7 = Saturday. */
export function weekRange(t: number, weekStartsOn: number): Range {
  const d = date(t);
  const diff = (d.getDay() - (weekStartsOn - 1) + 7) % 7;
  return {
    start: sec(new Date(d.getFullYear(), d.getMonth(), d.getDate() - diff)),
    end: sec(new Date(d.getFullYear(), d.getMonth(), d.getDate() - diff + 7)),
  };
}

export function monthRange(t: number): Range {
  const d = date(t);
  return { start: sec(new Date(d.getFullYear(), d.getMonth(), 1)), end: sec(new Date(d.getFullYear(), d.getMonth() + 1, 1)) };
}

/** Day starts in [start, end). */
export function daysIn(range: Range): number[] {
  const out: number[] = [];
  for (let t = range.start; t < range.end; t = dayStart(1, t)) out.push(t);
  return out;
}

const pad = (n: number) => String(n).padStart(2, '0');
const MONTHS = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
export const WEEKDAYS = ['Sunday', 'Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday'];

/** "2026-12-21" */
export const isoDate = (t: number) => { const d = date(t); return `${d.getFullYear()}-${pad(d.getMonth() + 1)}-${pad(d.getDate())}`; };
/** "14:05" */
export const hhmm = (t: number) => { const d = date(t); return `${pad(d.getHours())}:${pad(d.getMinutes())}`; };
/** "2:05 PM" */
export function timeText(t: number): string {
  const d = date(t);
  const h = d.getHours() % 12 || 12;
  return `${h}:${pad(d.getMinutes())} ${d.getHours() < 12 ? 'AM' : 'PM'}`;
}
/** "Dec 21" */
export const shortDate = (t: number) => { const d = date(t); return `${MONTHS[d.getMonth()]} ${d.getDate()}`; };
/** "Monday, Dec 21" */
export const longDate = (t: number) => `${WEEKDAYS[date(t).getDay()]}, ${shortDate(t)}`;
/** "Mon" */
export const weekdayShort = (t: number) => WEEKDAYS[date(t).getDay()].slice(0, 3);
/** "December 2026" */
export const monthTitle = (t: number) => date(t).toLocaleString('en-US', { month: 'long', year: 'numeric' });

/** Value for <input type="datetime-local">. */
export const toLocalInput = (t: number) => `${isoDate(t)}T${hhmm(t)}`;
/** Parses <input type="datetime-local"> ("2026-12-21T14:05"); null if invalid. */
export function fromLocalInput(v: string): number | null {
  const m = /^(\d{4})-(\d{2})-(\d{2})T(\d{2}):(\d{2})/.exec(v);
  if (!m) return null;
  const d = new Date(+m[1], +m[2] - 1, +m[3], +m[4], +m[5]);
  return Number.isNaN(d.getTime()) ? null : sec(d);
}
/** Parses <input type="date"> as the start of that local day. */
export function fromDateInput(v: string): number | null {
  const m = /^(\d{4})-(\d{2})-(\d{2})$/.exec(v);
  return m ? sec(new Date(+m[1], +m[2] - 1, +m[3])) : null;
}
