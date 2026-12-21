import { describe, expect, it } from 'vitest';
import * as G from '../../src/core/goals';
import type { GoalDraft } from '../../src/core/goals';
import { at, withProfile } from './helpers';

const code = (fn: () => unknown) => { try { fn(); } catch (e) { return (e as { code: string }).code; } return 'no error'; };
const draft = (categoryId: string, extra: Partial<GoalDraft> = {}): GoalDraft => ({
  categoryId, activityId: null, subjectId: null, metric: 'minutes', target: 600, period: 'weekly', repeats: true, endAt: null, ...extra,
});

function log(ctx: ReturnType<typeof withProfile>, cat: string, start: number, minutes: number, extra: Record<string, string | null> = {}) {
  return ctx.app.editor.addManual(ctx.user.id, { startAt: start, endAt: start + minutes * 60, categoryId: cat, subjectId: null, activityId: null, note: null, ...extra });
}

describe('Goals', () => {
  it('starts at the beginning of the current period, so earlier time this week counts', () => {
    const ctx = withProfile(at(2026, 3, 4, 12)); // Wednesday
    log(ctx, ctx.study.id, at(2026, 3, 2, 9), 120);
    log(ctx, ctx.study.id, at(2026, 2, 27, 9), 120); // last week
    const g = ctx.app.goals.create(ctx.user.id, draft(ctx.study.id));
    expect(g.startAt).toBe(at(2026, 3, 2));
    const p = ctx.app.goals.progress(g);
    expect(p).toMatchObject({ value: 7200, target: 36000, isMet: false });
    expect(p.fraction).toBeCloseTo(0.2);
    expect(G.progressText(p)).toBe('2h of 10h');
  });

  it('validates drafts', () => {
    const ctx = withProfile(at(2026, 3, 4, 12));
    const { app, user, study, workout, calculus, lecture, run } = ctx;
    expect(code(() => app.goals.create(user.id, draft('nope')))).toBe('categoryUnavailable');
    expect(code(() => app.goals.create(user.id, draft(study.id, { activityId: lecture.id, subjectId: calculus.id })))).toBe('bothSubcategories');
    expect(code(() => app.goals.create(user.id, draft(study.id, { activityId: run.id })))).toBe('subcategoryUnavailable');
    expect(code(() => app.goals.create(user.id, draft(study.id, { subjectId: lecture.id })))).toBe('subcategoryUnavailable');
    expect(code(() => app.goals.create(user.id, draft(study.id, { target: 0 })))).toBe('invalidTarget');
    expect(code(() => app.goals.create(user.id, draft(study.id, { period: 'daily', target: 1441 })))).toBe('invalidTarget');
    expect(code(() => app.goals.create(user.id, draft(study.id, { metric: 'sessions', target: 101 })))).toBe('invalidTarget');
    expect(code(() => app.goals.create(user.id, draft(study.id, { repeats: false })))).toBe('endDateRequired');
    expect(code(() => app.goals.create(user.id, draft(study.id, { repeats: false, endAt: at(2026, 3, 1) })))).toBe('endDateInPast');
    expect(app.goals.create(user.id, draft(workout.id, { activityId: run.id, metric: 'sessions', target: 3 })).target).toBe(3);
    expect(G.maxTarget({ metric: 'minutes', period: 'monthly' })).toBe(31 * 1440);
  });

  it('counts sessions of at least 10 minutes that start in the period, and filters by sub category', () => {
    const ctx = withProfile(at(2026, 3, 4, 20));
    const { app, user, workout, run, walk } = ctx;
    const g = app.goals.create(user.id, draft(workout.id, { activityId: run.id, metric: 'sessions', target: 3 }));
    log(ctx, workout.id, at(2026, 3, 2, 7), 30, { activityId: run.id });
    log(ctx, workout.id, at(2026, 3, 3, 7), 5, { activityId: run.id });
    log(ctx, workout.id, at(2026, 3, 4, 7), 30, { activityId: walk.id });
    log(ctx, workout.id, at(2026, 3, 1, 23, 50), 30, { activityId: run.id }); // starts last week
    expect(app.goals.progress(g).value).toBe(1);
    const running = app.timer.start(user.id, { categoryId: workout.id, activityId: run.id });
    expect(app.goals.progress(g).value).toBe(1);
    ctx.clock.minutes(10);
    expect(app.goals.progress(g).value).toBe(2);
    const [impact] = app.goals.impacts(user.id, running, app.timer.running(user.id));
    expect(impact.added).toBe(1);
    expect(G.impactText(impact)).toBe('+1 session, now 2 of 3 sessions');
    expect(G.impactText({ ...impact, added: 0 })).toBe('Under 10 min, so not counted as a session');
    expect(impact.title).toBe('Run, 3 sessions a week');
  });

  it('time goals split sessions at the period edge and count a running one up to now', () => {
    const ctx = withProfile(at(2026, 3, 3, 0, 30));
    const g = ctx.app.goals.create(ctx.user.id, draft(ctx.study.id, { period: 'daily', target: 60 }));
    log(ctx, ctx.study.id, at(2026, 3, 2, 23, 30), 45);
    expect(ctx.app.goals.progress(g).value).toBe(15 * 60);
    const s = ctx.app.timer.start(ctx.user.id, { categoryId: ctx.study.id });
    ctx.clock.minutes(20);
    expect(ctx.app.goals.progress(g).value).toBe(35 * 60);
    const [i] = ctx.app.goals.impacts(ctx.user.id, s, ctx.app.timer.running(ctx.user.id));
    expect(G.impactText(i)).toBe('+20m, now 35m of 1h');
    expect(ctx.app.goals.impacts(ctx.user.id, { categoryId: ctx.workout.id, subjectId: null, activityId: null })).toEqual([]);
  });

  it('versions changes: past periods keep their old target', () => {
    const ctx = withProfile(at(2026, 3, 4, 12));
    const { app, user, study } = ctx;
    const g = app.goals.create(user.id, draft(study.id, { target: 120 }));
    log(ctx, study.id, at(2026, 3, 3, 9), 150);
    ctx.clock.t = at(2026, 3, 11, 12);
    const v2 = app.goals.update(user.id, g.seriesId, draft(study.id, { target: 600 }));
    expect(v2.seriesId).toBe(g.seriesId);
    expect(v2.id).not.toBe(g.id);
    expect(app.goals.versions(user.id, g.seriesId)).toHaveLength(2);
    expect(app.goals.list(user.id)).toEqual([v2]);
    const [lastWeek] = app.goals.history(v2);
    expect(lastWeek).toMatchObject({ target: 7200, isMet: true });
    expect(G.footnote(v2, app.goals.history(v2), ctx.clock.t, 2)).toBe('Hit 1 of last week');
  });

  it('edits only the schedule in place, and pause/archive/delete', () => {
    const ctx = withProfile(at(2026, 3, 4, 12));
    const { app, user, study } = ctx;
    const g = app.goals.create(user.id, draft(study.id));
    expect(app.goals.update(user.id, g.seriesId, draft(study.id))).toEqual(g);
    const oneOff = app.goals.update(user.id, g.seriesId, draft(study.id, { repeats: false, endAt: at(2026, 4, 1) }));
    expect(oneOff).toMatchObject({ id: g.id, repeats: false, endAt: at(2026, 4, 1) });
    expect(G.schedule(oneOff)).toBe('Until Mar 31');
    expect(G.schedule(g)).toBe('Repeats weekly');
    expect(app.goals.setStatus(user.id, g.seriesId, 'paused').status).toBe('paused');
    expect(app.goals.setStatus(user.id, g.seriesId, 'paused').status).toBe('paused');
    expect(app.goals.impacts(user.id, { categoryId: study.id, subjectId: null, activityId: null })).toEqual([]);
    app.goals.remove(user.id, g.seriesId);
    expect(app.goals.list(user.id)).toEqual([]);
    expect(code(() => app.goals.remove(user.id, g.seriesId))).toBe('notFound');
    expect(code(() => app.goals.update(user.id, g.seriesId, draft(study.id)))).toBe('notFound');
  });

  it('one-off goals end, show their last period, and count periods left', () => {
    const ctx = withProfile(at(2026, 3, 4, 12));
    const g = ctx.app.goals.create(ctx.user.id, draft(ctx.study.id, { repeats: false, endAt: at(2026, 3, 23) }));
    expect(G.periodsLeft(g, ctx.clock.t, 2)).toBe(3);
    expect(G.footnote(g, [], ctx.clock.t, 2)).toBe('One-off goal, 3 weeks left');
    ctx.clock.t = at(2026, 3, 30);
    expect(G.footnote(g, [], ctx.clock.t, 2)).toBe('Ended Mar 22');
    expect(G.periodsLeft(g, ctx.clock.t, 2)).toBe(0);
    expect(ctx.app.goals.progress(g).window).toEqual({ start: at(2026, 3, 16), end: at(2026, 3, 23) });
    expect(ctx.app.goals.impacts(ctx.user.id, { categoryId: ctx.study.id, subjectId: null, activityId: null })).toEqual([]);
    expect(G.goalWindow(g, at(2026, 1, 1), 2)).toBeNull();
    expect(G.footnote({ ...g, endAt: at(2026, 3, 10) }, [], at(2026, 3, 4), 2)).toBe('One-off goal, 2 weeks left');
  });

  it('history: first period, several periods, and the daily/monthly ranges', () => {
    const ctx = withProfile(at(2026, 3, 4, 12));
    const g = ctx.app.goals.create(ctx.user.id, draft(ctx.study.id, { period: 'daily', target: 30 }));
    expect(ctx.app.goals.history(g)).toEqual([]);
    expect(G.footnote(g, [], ctx.clock.t, 2)).toBe('First day');
    ctx.clock.t = at(2026, 3, 9, 12);
    log(ctx, ctx.study.id, at(2026, 3, 5, 9), 40);
    const h = ctx.app.goals.history(g);
    expect(h).toHaveLength(4);
    expect(h.map((p) => p.isMet)).toEqual([true, false, false, false]);
    expect(G.footnote(g, h, ctx.clock.t, 2)).toBe('Hit 1 of last 4 days');
    expect(G.periodRange('monthly', at(2026, 3, 9), 2)).toEqual({ start: at(2026, 3, 1), end: at(2026, 4, 1) });
  });

  it('names goals after their sub category', () => {
    const ctx = withProfile();
    const g = ctx.app.goals.create(ctx.user.id, draft(ctx.study.id, { subjectId: ctx.calculus.id }));
    expect(ctx.app.goals.name(g)).toEqual({ name: 'Calculus', color: '#3340C4' });
    expect(ctx.app.goals.name({ ...g, categoryId: 'x', subjectId: null })).toEqual({ name: 'Unknown', color: '#808080' });
  });

  it('writes goals in words', () => {
    expect(G.shortTarget(45)).toBe('45 min');
    expect(G.shortTarget(90)).toBe('1.5 h');
    expect(G.amount('minutes', 1)).toBe('1 minute');
    expect(G.amount('minutes', 45)).toBe('45 minutes');
    expect(G.amount('minutes', 60)).toBe('1 hour');
    expect(G.amount('minutes', 600)).toBe('10 hours');
    expect(G.amount('sessions', 1)).toBe('1 session');
    expect(G.sentence('Study', draft('x'))).toBe('Study 10 hours every week');
    expect(G.sentence('Lecture', draft('x', { metric: 'sessions', target: 4, period: 'daily', repeats: false, endAt: at(2026, 2, 11) }))).toBe('Lecture 4 sessions a day until Feb 10');
    expect(G.sentence('X', draft('x', { repeats: false }))).toBe('X 10 hours a week');
    expect(G.weekNote(2)).toBe('Weeks run Monday to Sunday.');
    expect(G.weekNote(1)).toBe('Weeks run Sunday to Saturday.');
    expect(G.weekNote(0)).toBe('Weeks run Monday to Sunday.');
    expect(G.contribution({ deletedAt: 5 } as never, {} as never, { start: 0, end: 1 }, 0)).toBe(0);
  });
});
