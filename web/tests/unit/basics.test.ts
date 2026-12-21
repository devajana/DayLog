import { describe, expect, it } from 'vitest';
import * as D from '../../src/core/dates';
import { clock, cleanName, short } from '../../src/core/format';
import { checkInIntervalOf, weekStartOf } from '../../src/core/types';
import { at } from './helpers';

describe('dates (America/New_York)', () => {
  it('splits days at local midnight, including 23- and 25-hour DST days', () => {
    expect(D.dayRange(at(2026, 3, 2, 15))).toEqual({ start: at(2026, 3, 2), end: at(2026, 3, 3) });
    const spring = D.dayRange(at(2026, 3, 8, 12));
    expect(spring.end - spring.start).toBe(23 * 3600);
    const fall = D.dayRange(at(2026, 11, 1, 12));
    expect(fall.end - fall.start).toBe(25 * 3600);
    expect(D.dayStart(-1, at(2026, 3, 1, 5))).toBe(at(2026, 2, 28));
  });

  it('builds weeks from the chosen first day', () => {
    // 2026-03-04 is a Wednesday.
    expect(D.weekRange(at(2026, 3, 4, 10), 2).start).toBe(at(2026, 3, 2));
    expect(D.weekRange(at(2026, 3, 4, 10), 1).start).toBe(at(2026, 3, 1));
    expect(D.weekRange(at(2026, 3, 4, 10), 4).start).toBe(at(2026, 3, 4));
    expect(D.weekRange(at(2026, 3, 4, 10), 5).start).toBe(at(2026, 2, 26));
    expect(D.daysIn(D.weekRange(at(2026, 3, 8, 10), 2))).toHaveLength(7);
  });

  it('builds months', () => {
    expect(D.monthRange(at(2026, 2, 14))).toEqual({ start: at(2026, 2, 1), end: at(2026, 3, 1) });
    expect(D.daysIn(D.monthRange(at(2026, 2, 14)))).toHaveLength(28);
    expect(D.monthRange(at(2026, 12, 31, 23)).end).toBe(at(2027, 1, 1));
  });

  it('formats and parses', () => {
    const t = at(2026, 12, 21, 14, 5);
    expect(D.isoDate(t)).toBe('2026-12-21');
    expect(D.hhmm(t)).toBe('14:05');
    expect(D.timeText(t)).toBe('2:05 PM');
    expect(D.timeText(at(2026, 12, 21, 0, 7))).toBe('12:07 AM');
    expect(D.shortDate(t)).toBe('Dec 21');
    expect(D.longDate(t)).toBe('Monday, Dec 21');
    expect(D.weekdayShort(t)).toBe('Mon');
    expect(D.monthTitle(t)).toBe('December 2026');
    expect(D.fromLocalInput(D.toLocalInput(t))).toBe(t);
    expect(D.fromLocalInput('nope')).toBeNull();
    expect(D.fromDateInput('2026-12-21')).toBe(at(2026, 12, 21));
    expect(D.fromDateInput('21/12/2026')).toBeNull();
  });
});

describe('format', () => {
  it('writes clocks and short durations', () => {
    expect(clock(9)).toBe('0:00:09');
    expect(clock(3723)).toBe('1:02:03');
    expect(clock(27 * 3600)).toBe('27:00:00');
    expect(clock(-5)).toBe('0:00:00');
    expect(short(0)).toBe('0m');
    expect(short(59)).toBe('0m');
    expect(short(12 * 60)).toBe('12m');
    expect(short(3600)).toBe('1h');
    expect(short(5100)).toBe('1h 25m');
    expect(short(-1)).toBe('0m');
  });

  it('cleans names', () => {
    expect(cleanName('  a   b ', 40)).toEqual({ name: 'a b' });
    expect(cleanName('   ', 40)).toEqual({ error: 'Please enter a name.' });
    expect(cleanName('x'.repeat(41), 40)).toEqual({ error: 'Names can be at most 40 characters.' });
  });

  it('reads settings with safe defaults', () => {
    expect(weekStartOf({})).toBe(2);
    expect(weekStartOf({ weekStartsOn: 1 })).toBe(1);
    expect(weekStartOf({ weekStartsOn: 9 })).toBe(2);
    expect(checkInIntervalOf({})).toBe(1800);
    expect(checkInIntervalOf({ checkInMinutes: 15 })).toBe(900);
    expect(checkInIntervalOf({ checkInMinutes: 7 })).toBe(1800);
  });
});
