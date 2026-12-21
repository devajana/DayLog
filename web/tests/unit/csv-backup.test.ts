import { describe, expect, it } from 'vitest';
import { exportBackup, importBackup } from '../../src/core/backup';
import { csvFileName, escapeField, safe, sessionsCsv } from '../../src/core/csv';
import { DayLog } from '../../src/core/app';
import { MemoryPersistence, Store } from '../../src/core/store';
import { at, withProfile } from './helpers';

const code = (fn: () => unknown) => { try { fn(); } catch (e) { return (e as { code: string }).code; } return 'no error'; };

describe('CSV', () => {
  it('exports sessions oldest first with local times, escaping and formula defusing', () => {
    const ctx = withProfile(at(2026, 3, 3, 9));
    const { app, user, study, calculus, lecture } = ctx;
    app.editor.addManual(user.id, { startAt: at(2026, 3, 2, 23, 30), endAt: at(2026, 3, 3, 0, 45), categoryId: study.id, subjectId: calculus.id, activityId: lecture.id, note: '=SUM(A1), "quoted"\nline' });
    app.editor.addManual(user.id, { startAt: at(2026, 3, 2, 9), endAt: at(2026, 3, 2, 9, 25), categoryId: study.id, subjectId: null, activityId: null, note: null });
    const running = app.timer.start(user.id, { categoryId: study.id });
    ctx.clock.minutes(5);
    const lines = sessionsCsv(ctx.store, user.id, ctx.clock.t).split('\r\n');
    expect(lines[0]).toBe('Date,Start,End,Minutes,Duration,Category,Subject,Activity,Note,Ended by,Session ID');
    expect(lines[1]).toMatch(/^2026-03-02,09:00,09:25,25,0:25:00,Study,,,,stopped,/);
    expect(lines[2].startsWith(`2026-03-02,23:30,2026-03-03 00:45,75,1:15:00,Study,Calculus,Lecture,"'=SUM(A1), ""quoted""\nline",stopped,`)).toBe(true);
    expect(lines[3]).toBe(`2026-03-03,09:00,,5,0:05:00,Study,,,,running,${running.id}`);
    expect(lines.at(-1)).toBe('');
  });

  it('marks auto-ended sessions and names files safely', () => {
    const ctx = withProfile(at(2026, 3, 3, 9));
    const s = ctx.app.timer.start(ctx.user.id, { categoryId: ctx.study.id });
    ctx.clock.minutes(30); ctx.app.timer.markShown(s.id, 1); ctx.clock.minutes(31); ctx.app.timer.reconcileAll();
    expect(sessionsCsv(ctx.store, ctx.user.id, ctx.clock.t)).toContain('unanswered check-in');
    expect(csvFileName('Prak D.', at(2026, 12, 21))).toBe('DayLog-Prak-D-2026-12-21.csv');
    expect(csvFileName('///', at(2026, 12, 21))).toBe('DayLog-profile-2026-12-21.csv');
    expect(escapeField('plain')).toBe('plain');
    expect(safe('-5')).toBe("'-5");
    expect(safe('@x')).toBe("'@x");
    expect(safe('ok')).toBe('ok');
  });
});

describe('Backup', () => {
  it('exports everything and restores it on another device', () => {
    const ctx = withProfile(at(2026, 3, 3, 9));
    ctx.app.editor.addManual(ctx.user.id, { startAt: at(2026, 3, 2, 9), endAt: at(2026, 3, 2, 10), categoryId: ctx.study.id, subjectId: null, activityId: null, note: 'n' });
    ctx.app.timer.start(ctx.user.id, { categoryId: ctx.workout.id });
    const file = JSON.stringify(exportBackup(ctx.store, ctx.clock.t));
    const other = new Store(new MemoryPersistence());
    const result = importBackup(other, file);
    expect(result.added).toBeGreaterThan(10);
    const app2 = new DayLog(other, ctx.clock.now);
    expect(app2.users.list().map((u) => u.name)).toEqual(['Prak']);
    expect(app2.summary.day(ctx.user.id, at(2026, 3, 2)).total).toBe(3600);
    expect(app2.timer.running(ctx.user.id)).toBeDefined();
    // Importing twice changes nothing.
    expect(importBackup(other, file)).toMatchObject({ added: 0, updated: 0 });
  });

  it('newer rows win; a second running session is skipped; bad rows are skipped', () => {
    const ctx = withProfile(at(2026, 3, 3, 9));
    const backup = exportBackup(ctx.store, ctx.clock.t);
    ctx.clock.minutes(1);
    ctx.app.users.rename(ctx.user.id, 'Newer here');
    const s = ctx.app.timer.start(ctx.user.id, { categoryId: ctx.study.id });
    const older = { ...backup.tables.users[0], name: 'Older' };
    const otherRunning = { ...s, id: 'OTHER', updatedAt: s.updatedAt };
    const legacy = { ...s, id: 'LEGACY', endAt: s.startAt + 60, endReason: 'manual', checkInsShown: undefined, checkInShownAt: undefined, note: undefined };
    const text = JSON.stringify({ ...backup, tables: { ...backup.tables, users: [older, { id: 'bad' }], sessions: [otherRunning, legacy] } });
    const r = importBackup(ctx.store, text);
    expect(r).toMatchObject({ added: 1, updated: 0 });
    expect(ctx.store.read((tx) => tx.get('sessions', 'OTHER'))).toBeUndefined();
    expect(ctx.store.read((tx) => tx.get('users', 'bad'))).toBeUndefined();
    expect(ctx.app.users.find(ctx.user.id)?.name).toBe('Newer here');
    expect(ctx.store.read((tx) => tx.get('sessions', 'LEGACY'))).toMatchObject({ checkInsShown: 0, checkInShownAt: null, note: null });
    const newer = { ...backup.tables.users[0], name: 'From backup', updatedAt: ctx.clock.t + 100 };
    expect(importBackup(ctx.store, JSON.stringify({ ...backup, tables: { users: [newer] } })).updated).toBe(1);
    expect(ctx.app.users.find(ctx.user.id)?.name).toBe('From backup');
  });

  it('refuses files that are not backups', () => {
    const store = new Store(new MemoryPersistence());
    expect(code(() => importBackup(store, 'not json'))).toBe('badBackup');
    expect(code(() => importBackup(store, '{"format":"other"}'))).toBe('badBackup');
    expect(code(() => importBackup(store, '{"format":"daylog-backup","version":99,"tables":{}}'))).toBe('newerBackup');
  });
});
