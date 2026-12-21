import { describe, expect, it } from 'vitest';
import { tokenize } from '../../src/core/editor';
import { clampedSeconds } from '../../src/core/summary';
import { at, withProfile } from './helpers';

const code = (fn: () => unknown) => { try { fn(); } catch (e) { return (e as { code: string }).code; } return 'no error'; };

function finished(ctx: ReturnType<typeof withProfile>, cat: string, start: number, minutes: number, extra: Record<string, string | null> = {}) {
  return ctx.app.editor.addManual(ctx.user.id, { startAt: start, endAt: start + minutes * 60, categoryId: cat, subjectId: null, activityId: null, note: null, ...extra });
}

describe('Editor', () => {
  it('adds manual entries with the time rules', () => {
    const ctx = withProfile(at(2026, 3, 2, 18));
    const { app, user, study, calculus, run } = ctx;
    const base = { categoryId: study.id, subjectId: calculus.id, activityId: null, note: ' n ' };
    const s = app.editor.addManual(user.id, { ...base, startAt: at(2026, 3, 2, 9), endAt: at(2026, 3, 2, 10) });
    expect(s).toMatchObject({ endReason: 'manual', note: 'n' });
    expect(code(() => app.editor.addManual(user.id, { ...base, startAt: at(2026, 3, 2, 19), endAt: at(2026, 3, 2, 20) }))).toBe('startInFuture');
    expect(code(() => app.editor.addManual(user.id, { ...base, startAt: at(2026, 3, 2, 9), endAt: null }))).toBe('missingEnd');
    expect(code(() => app.editor.addManual(user.id, { ...base, startAt: at(2026, 3, 2, 9), endAt: at(2026, 3, 2, 8) }))).toBe('endBeforeStart');
    expect(code(() => app.editor.addManual(user.id, { ...base, startAt: at(2026, 3, 2, 9), endAt: at(2026, 3, 2, 19) }))).toBe('endInFuture');
    expect(code(() => app.editor.addManual(user.id, { ...base, categoryId: 'x', startAt: at(2026, 3, 2, 9), endAt: at(2026, 3, 2, 10) }))).toBe('categoryUnavailable');
    expect(code(() => app.editor.addManual(user.id, { ...base, subjectId: run.id, startAt: at(2026, 3, 2, 9), endAt: at(2026, 3, 2, 10) }))).toBe('invalidSubject');
    expect(code(() => app.editor.addManual(user.id, { ...base, activityId: run.id, startAt: at(2026, 3, 2, 9), endAt: at(2026, 3, 2, 10) }))).toBe('invalidActivity');
  });

  it('reports overlaps (a running session counts up to now)', () => {
    const ctx = withProfile(at(2026, 3, 2, 18));
    const a = finished(ctx, ctx.study.id, at(2026, 3, 2, 9), 60);
    finished(ctx, ctx.study.id, at(2026, 3, 2, 11), 60);
    ctx.app.timer.start(ctx.user.id, { categoryId: ctx.workout.id });
    ctx.clock.minutes(30);
    expect(ctx.app.editor.overlaps(ctx.user.id, at(2026, 3, 2, 9, 30), at(2026, 3, 2, 11, 30)).length).toBe(2);
    expect(ctx.app.editor.overlaps(ctx.user.id, at(2026, 3, 2, 9, 30), at(2026, 3, 2, 10, 30), a.id)).toEqual([]);
    expect(ctx.app.editor.overlaps(ctx.user.id, at(2026, 3, 2, 18, 10), null)).toHaveLength(1);
  });

  it('edits a finished session, keeping archived choices that did not change', () => {
    const ctx = withProfile(at(2026, 3, 2, 18));
    const { app, user, study, workout, calculus, lecture, run } = ctx;
    const s = finished(ctx, study.id, at(2026, 3, 2, 9), 60, { subjectId: calculus.id, activityId: lecture.id });
    app.categories.archiveSubcategory(user.id, calculus.id);
    const edit = { startAt: s.startAt, endAt: s.endAt, categoryId: study.id, subjectId: calculus.id, activityId: lecture.id, note: 'better' };
    expect(app.editor.save(user.id, s.id, edit).note).toBe('better');
    expect(app.editor.save(user.id, s.id, edit).note).toBe('better');
    expect(code(() => app.editor.save(user.id, s.id, { ...edit, endAt: null }))).toBe('missingEnd');
    expect(code(() => app.editor.save(user.id, s.id, { ...edit, categoryId: workout.id }))).toBe('invalidSubject');
    const moved = app.editor.save(user.id, s.id, { ...edit, categoryId: workout.id, subjectId: null, activityId: run.id });
    expect(moved.categoryId).toBe(workout.id);
    expect(code(() => app.editor.save(user.id, s.id, { ...edit, categoryId: 'nope' }))).toBe('categoryUnavailable');
    expect(code(() => app.editor.save(user.id, s.id, { ...edit, categoryId: workout.id, subjectId: null, activityId: lecture.id }))).toBe('invalidActivity');
    expect(app.editor.session(user.id, s.id).title).toBe('Workout · Run');
    expect(code(() => app.editor.session(user.id, 'nope'))).toBe('sessionNotFound');
  });

  it('keeps the auto-ended mark when the end time is fixed', () => {
    const ctx = withProfile(at(2026, 3, 2, 9));
    const s = ctx.app.timer.start(ctx.user.id, { categoryId: ctx.study.id });
    ctx.clock.minutes(30);
    ctx.app.timer.markShown(s.id, 1);
    ctx.clock.minutes(31);
    ctx.app.timer.reconcileAll();
    const fixed = ctx.app.editor.save(ctx.user.id, s.id, { startAt: s.startAt, endAt: s.startAt + 3000, categoryId: s.categoryId, subjectId: null, activityId: null, note: null });
    expect(fixed.endReason).toBe('unanswered_check_in');
  });

  it('edits a running session: no end allowed; moving the start answers the due check-ins', () => {
    const ctx = withProfile(at(2026, 3, 2, 9));
    const s = ctx.app.timer.start(ctx.user.id, { categoryId: ctx.study.id });
    ctx.clock.minutes(10);
    const edit = { startAt: s.startAt, endAt: null, categoryId: s.categoryId, subjectId: null, activityId: null, note: null };
    expect(code(() => ctx.app.editor.save(ctx.user.id, s.id, { ...edit, endAt: ctx.clock.t }))).toBe('runningSessionCannotHaveEnd');
    expect(code(() => ctx.app.editor.save(ctx.user.id, s.id, { ...edit, startAt: ctx.clock.t + 60 }))).toBe('startInFuture');
    const moved = ctx.app.editor.save(ctx.user.id, s.id, { ...edit, startAt: s.startAt - 3600 });
    expect(moved).toMatchObject({ checkInsAnswered: 2, endAt: null });
    expect(ctx.app.timer.checkInState(moved).kind).toBe('none');
  });

  it('deletes with undo; a running one comes back running unless another started', () => {
    const ctx = withProfile(at(2026, 3, 2, 9));
    const { app, clock, user, study, workout } = ctx;
    const s = app.timer.start(user.id, { categoryId: study.id });
    clock.minutes(5);
    app.editor.remove(user.id, s.id);
    expect(app.timer.running(user.id)).toBeUndefined();
    expect(app.editor.restore(user.id, s.id).endAt).toBeNull();
    clock.minutes(5);
    app.editor.remove(user.id, s.id);
    const deletedAt = clock.t;
    clock.minutes(1);
    app.timer.start(user.id, { categoryId: workout.id });
    expect(app.editor.restore(user.id, s.id)).toMatchObject({ endAt: deletedAt, endReason: 'manual', deletedAt: null });
    expect(code(() => app.editor.restore(user.id, s.id))).toBe('sessionNotFound');
    expect(code(() => app.editor.remove(user.id, 'nope'))).toBe('sessionNotFound');
  });

  it('searches notes by word prefix, ignoring case and accents', () => {
    const ctx = withProfile(at(2026, 3, 2, 18));
    finished(ctx, ctx.study.id, at(2026, 3, 2, 9), 30, { note: 'Calculus lecture, chapter 3' });
    finished(ctx, ctx.study.id, at(2026, 3, 2, 10), 30, { note: 'Café notes about calc' });
    finished(ctx, ctx.study.id, at(2026, 3, 2, 11), 30);
    const s = ctx.app.editor.search.bind(ctx.app.editor);
    expect(s(ctx.user.id, 'calc').length).toBe(2);
    expect(s(ctx.user.id, 'CALC lec').length).toBe(1);
    expect(s(ctx.user.id, 'cafe')[0].session.note).toBe('Café notes about calc');
    expect(s(ctx.user.id, '"OR*')).toEqual([]);
    expect(s(ctx.user.id, '   ')).toEqual([]);
    expect(s(ctx.user.id, 'calc', 1)).toHaveLength(1);
    expect(tokenize('Hello, wörld! 42')).toEqual(['hello', 'world', '42']);
  });
});

describe('Summary', () => {
  it('totals a day by category with subject and activity breakdowns', () => {
    const ctx = withProfile(at(2026, 3, 2, 22));
    const { app, user, study, workout, calculus, lecture, run } = ctx;
    finished(ctx, study.id, at(2026, 3, 2, 9), 60, { subjectId: calculus.id, activityId: lecture.id });
    finished(ctx, study.id, at(2026, 3, 2, 11), 30);
    finished(ctx, workout.id, at(2026, 3, 2, 7), 20, { activityId: run.id });
    finished(ctx, workout.id, at(2026, 3, 1, 7), 20);
    const day = app.summary.day(user.id, at(2026, 3, 2, 12));
    expect(day.total).toBe(110 * 60);
    expect(day.categories.map((c) => [c.name, c.seconds, c.sessionCount])).toEqual([['Study', 5400, 2], ['Workout', 1200, 1]]);
    expect(day.categories[0].subjects).toEqual([{ id: calculus.id, name: 'Calculus', seconds: 3600 }, { id: null, name: 'No subject', seconds: 1800 }]);
    expect(day.categories[1].subjects).toEqual([]);
    expect(day.categories[1].activities).toEqual([{ id: run.id, name: 'Run', seconds: 1200 }]);
    expect(day.sessions.map((s) => s.session.startAt)).toEqual([at(2026, 3, 2, 11), at(2026, 3, 2, 9), at(2026, 3, 2, 7)]);
  });

  it('splits a session across midnight and counts a running one up to now', () => {
    const ctx = withProfile(at(2026, 3, 3, 1));
    finished(ctx, ctx.study.id, at(2026, 3, 2, 23), 90);
    expect(ctx.app.summary.day(ctx.user.id, at(2026, 3, 2, 12)).total).toBe(3600);
    expect(ctx.app.summary.day(ctx.user.id, at(2026, 3, 3, 12)).total).toBe(1800);
    ctx.app.timer.start(ctx.user.id, { categoryId: ctx.workout.id });
    ctx.clock.minutes(15);
    expect(ctx.app.summary.day(ctx.user.id, ctx.clock.t).total).toBe(1800 + 900);
  });

  it('counts a zero-length session in its day', () => {
    const ctx = withProfile(at(2026, 3, 2, 18));
    finished(ctx, ctx.study.id, at(2026, 3, 2, 9), 0);
    const day = ctx.app.summary.day(ctx.user.id, at(2026, 3, 2, 9));
    expect(day.sessions).toHaveLength(1);
    expect(day.categories[0].sessionCount).toBe(1);
  });

  it('builds weeks and months with a best day', () => {
    const ctx = withProfile(at(2026, 3, 8, 22));
    finished(ctx, ctx.study.id, at(2026, 3, 3, 9), 60);
    finished(ctx, ctx.study.id, at(2026, 3, 5, 9), 120);
    finished(ctx, ctx.workout.id, at(2026, 3, 5, 18), 30);
    const week = ctx.app.summary.week(ctx.user.id, at(2026, 3, 4), 2);
    expect(week.days).toHaveLength(7);
    expect(week.total).toBe(210 * 60);
    expect(week.bestDay?.start).toBe(at(2026, 3, 5));
    expect(week.categories.map((c) => c.name)).toEqual(['Study', 'Workout']);
    const month = ctx.app.summary.month(ctx.user.id, at(2026, 3, 20));
    expect(month.days).toHaveLength(31);
    expect(month.total).toBe(210 * 60);
    expect(ctx.app.summary.month(ctx.user.id, at(2026, 1, 20)).bestDay).toBeNull();
  });

  it('shows archived categories that have time, and unknown ones safely', () => {
    const ctx = withProfile(at(2026, 3, 2, 22));
    finished(ctx, ctx.study.id, at(2026, 3, 2, 9), 60);
    ctx.app.categories.archiveCategory(ctx.user.id, ctx.study.id);
    expect(ctx.app.summary.day(ctx.user.id, at(2026, 3, 2)).categories[0].name).toBe('Study');
    ctx.store.write((tx) => {
      const s = tx.all('sessions')[0];
      tx.put('sessions', { ...s, categoryId: 'gone', subjectId: 'gone-too' });
    });
    const c = ctx.app.summary.day(ctx.user.id, at(2026, 3, 2)).categories[0];
    expect(c).toMatchObject({ name: 'Unknown', color: '#808080', subjects: [{ id: 'gone-too', name: 'Unknown', seconds: 3600 }] });
  });

  it('clamps seconds to a range', () => {
    const s = { startAt: 100, endAt: 200 } as never;
    expect(clampedSeconds(s, { start: 150, end: 300 }, 0)).toBe(50);
    expect(clampedSeconds(s, { start: 300, end: 400 }, 0)).toBe(0);
  });
});
