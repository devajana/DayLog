import { describe, expect, it } from 'vitest';
import { unansweredExpired } from '../../src/core/timer';
import { withProfile } from './helpers';

const code = (fn: () => unknown) => { try { fn(); } catch (e) { return (e as { code: string }).code; } return 'no error'; };

describe('Timer: start, stop, switch', () => {
  it('starts with details and stops at the tap', () => {
    const { app, clock, user, study, calculus, lecture } = withProfile();
    const s = app.timer.start(user.id, { categoryId: study.id, subjectId: calculus.id, activityId: lecture.id });
    expect(s).toMatchObject({ startAt: clock.t, endAt: null, endReason: null, checkInInterval: 1800, checkInsAnswered: 0 });
    expect(app.timer.details(s).title).toBe('Study · Calculus · Lecture');
    expect(app.timer.running(user.id)?.id).toBe(s.id);
    clock.minutes(45);
    const stopped = app.timer.stop(user.id);
    expect(stopped).toMatchObject({ endAt: clock.t, endReason: 'manual' });
    expect(app.timer.running(user.id)).toBeUndefined();
    expect(code(() => app.timer.stop(user.id))).toBe('notRunning');
  });

  it('never runs two sessions: start throws while one runs', () => {
    const { app, user, study, workout } = withProfile();
    app.timer.start(user.id, { categoryId: study.id });
    expect(code(() => app.timer.start(user.id, { categoryId: workout.id }))).toBe('sessionAlreadyRunning');
    expect(app.timer.allRunning()).toHaveLength(1);
  });

  it('stop and start ends the old one and starts the new one at the same moment', () => {
    const { app, clock, user, study, workout, run } = withProfile();
    const first = app.timer.start(user.id, { categoryId: study.id });
    clock.minutes(10);
    const { stopped, started } = app.timer.stopAndStart(user.id, { categoryId: workout.id, activityId: run.id });
    expect(stopped).toMatchObject({ id: first.id, endAt: clock.t, endReason: 'manual' });
    expect(started.startAt).toBe(clock.t);
    expect(app.timer.running(user.id)?.id).toBe(started.id);
    expect(app.timer.stopAndStart(user.id, { categoryId: study.id }).stopped?.id).toBe(started.id);
  });

  it('a failed switch leaves the old session running', () => {
    const { app, user, study, workout, calculus } = withProfile();
    const first = app.timer.start(user.id, { categoryId: study.id });
    expect(code(() => app.timer.stopAndStart(user.id, { categoryId: workout.id, subjectId: calculus.id }))).toBe('invalidSubject');
    expect(app.timer.running(user.id)?.id).toBe(first.id);
  });

  it('validates the category, subject and activity', () => {
    const { app, user, study, workout, calculus, lecture, run } = withProfile();
    const other = app.users.create('Rick');
    expect(code(() => app.timer.start(user.id, { categoryId: 'nope' }))).toBe('categoryUnavailable');
    expect(code(() => app.timer.start(other.id, { categoryId: study.id }))).toBe('categoryUnavailable');
    expect(code(() => app.timer.start(user.id, { categoryId: study.id, activityId: run.id }))).toBe('invalidActivity');
    expect(code(() => app.timer.start(user.id, { categoryId: study.id, subjectId: lecture.id }))).toBe('invalidSubject');
    app.categories.archiveSubcategory(user.id, calculus.id);
    expect(code(() => app.timer.start(user.id, { categoryId: study.id, subjectId: calculus.id }))).toBe('invalidSubject');
    app.categories.archiveCategory(user.id, workout.id);
    expect(code(() => app.timer.start(user.id, { categoryId: workout.id }))).toBe('categoryUnavailable');
  });

  it('profiles are independent', () => {
    const { app, user, study } = withProfile();
    const other = app.users.create('Rick');
    const [oStudy] = app.categories.categories(other.id);
    app.timer.start(user.id, { categoryId: study.id });
    app.timer.start(other.id, { categoryId: oStudy.id });
    expect(app.timer.allRunning()).toHaveLength(2);
    expect(app.timer.recent(other.id)).toHaveLength(1);
  });

  it('uses the profile’s check-in interval for new sessions', () => {
    const { app, user, study } = withProfile();
    app.users.updateSettings(user.id, { checkInMinutes: 15 });
    expect(app.timer.start(user.id, { categoryId: study.id }).checkInInterval).toBe(900);
  });

  it('pre-selects the last choices while they are still active', () => {
    const { app, clock, user, study, calculus, lecture } = withProfile();
    expect(app.timer.lastChoices(user.id, study.id)).toEqual({ categoryId: study.id, subjectId: null, activityId: null });
    app.timer.start(user.id, { categoryId: study.id, subjectId: calculus.id, activityId: lecture.id });
    app.timer.stop(user.id);
    clock.advance(1);
    expect(app.timer.lastChoices(user.id, study.id)).toEqual({ categoryId: study.id, subjectId: calculus.id, activityId: lecture.id });
    app.categories.archiveSubcategory(user.id, calculus.id);
    expect(app.timer.lastChoices(user.id, study.id).subjectId).toBeNull();
  });

  it('saves notes trimmed, empty as none, and at most 2,000 characters', () => {
    const { app, user, study } = withProfile();
    const s = app.timer.start(user.id, { categoryId: study.id });
    app.timer.stop(user.id);
    expect(app.timer.setNote(user.id, s.id, '  chapter 3  ').note).toBe('chapter 3');
    const same = app.timer.setNote(user.id, s.id, 'chapter 3');
    expect(same.note).toBe('chapter 3');
    expect(app.timer.setNote(user.id, s.id, '   ').note).toBeNull();
    expect(code(() => app.timer.setNote(user.id, s.id, 'x'.repeat(2001)))).toBe('noteTooLong');
    expect(app.timer.setNote(user.id, s.id, 'x'.repeat(2000)).note).toHaveLength(2000);
    expect(code(() => app.timer.setNote(user.id, 'nope', 'x'))).toBe('sessionNotFound');
  });

  it('corrects end times within start..now', () => {
    const { app, clock, user, study } = withProfile();
    const s = app.timer.start(user.id, { categoryId: study.id });
    expect(code(() => app.timer.setEndTime(user.id, s.id, clock.t))).toBe('invalidEndTime');
    clock.minutes(60);
    app.timer.stop(user.id);
    expect(app.timer.setEndTime(user.id, s.id, s.startAt + 600).endAt).toBe(s.startAt + 600);
    expect(app.timer.setEndTime(user.id, s.id, s.startAt + 600).endAt).toBe(s.startAt + 600);
    expect(code(() => app.timer.setEndTime(user.id, s.id, s.startAt - 1))).toBe('invalidEndTime');
    expect(code(() => app.timer.setEndTime(user.id, s.id, clock.t + 1))).toBe('invalidEndTime');
  });

  it('"I stopped earlier" ends a running session at a past moment', () => {
    const { app, clock, user, study } = withProfile();
    const s = app.timer.start(user.id, { categoryId: study.id });
    clock.minutes(90);
    expect(code(() => app.timer.stopAt(user.id, s.id, clock.t + 5))).toBe('invalidEndTime');
    expect(app.timer.stopAt(user.id, s.id, s.startAt + 1200)).toMatchObject({ endAt: s.startAt + 1200, endReason: 'manual' });
    expect(code(() => app.timer.stopAt(user.id, s.id, s.startAt + 1200))).toBe('notRunning');
  });

  it('stops a session by id (check-in Stop) only while running', () => {
    const { app, user, study } = withProfile();
    const s = app.timer.start(user.id, { categoryId: study.id });
    expect(app.timer.stopSession(s.id)?.endReason).toBe('manual');
    expect(app.timer.stopSession(s.id)).toBeUndefined();
    expect(app.timer.stopSession('nope')).toBeUndefined();
  });

  it('shows details for unknown categories gracefully', () => {
    const { app, user, study } = withProfile();
    const s = app.timer.start(user.id, { categoryId: study.id });
    const d = app.timer.details({ ...s, categoryId: 'gone', subjectId: 'gone' });
    expect(d).toMatchObject({ categoryName: 'Unknown', color: '#808080', subjectName: null, title: 'Unknown' });
  });
});

describe('Timer: check-ins', () => {
  it('nothing is due before the first interval', () => {
    const { app, clock, user, study } = withProfile();
    const s = app.timer.start(user.id, { categoryId: study.id });
    clock.minutes(29);
    expect(app.timer.checkInState(app.timer.running(user.id)!)).toEqual({ kind: 'none', nextAt: s.startAt + 1800 });
  });

  it('a check-in shown and answered keeps the timer going', () => {
    const { app, clock, user, study } = withProfile();
    const s = app.timer.start(user.id, { categoryId: study.id });
    clock.minutes(30);
    expect(app.timer.checkInState(app.timer.running(user.id)!)).toEqual({ kind: 'due', number: 1, dueAt: s.startAt + 1800 });
    app.timer.markShown(s.id, 1);
    clock.minutes(5);
    expect(app.timer.answerCheckIn(s.id)).toMatchObject({ checkInsAnswered: 1, endAt: null });
    expect(app.timer.checkInState(app.timer.running(user.id)!).kind).toBe('none');
    // Answering again before the next one is due changes nothing.
    expect(app.timer.answerCheckIn(s.id)?.checkInsAnswered).toBe(1);
  });

  it('a check-in shown and ignored for a whole interval ends the session at its due time', () => {
    const { app, clock, user, study } = withProfile();
    const s = app.timer.start(user.id, { categoryId: study.id });
    clock.minutes(30);
    app.timer.markShown(s.id, 1);
    clock.minutes(30);
    expect(app.timer.reconcileAll()).toEqual([]); // exactly at the window's end: still open
    clock.advance(1);
    const [ended] = app.timer.reconcileAll();
    expect(ended).toMatchObject({ id: s.id, endAt: s.startAt + 1800, endReason: 'unanswered_check_in' });
    expect(app.timer.running(user.id)).toBeUndefined();
  });

  it('answering after the window has passed ends the session instead', () => {
    const { app, clock, user, study } = withProfile();
    const s = app.timer.start(user.id, { categoryId: study.id });
    clock.minutes(30);
    app.timer.markShown(s.id, 1);
    clock.minutes(61);
    expect(app.timer.answerCheckIn(s.id)).toMatchObject({ endReason: 'unanswered_check_in', endAt: s.startAt + 1800 });
    expect(app.timer.answerCheckIn(s.id)).toBeUndefined();
  });

  it('check-ins that fell due while the page was closed never end the session by themselves', () => {
    const { app, clock, user, study } = withProfile();
    const s = app.timer.start(user.id, { categoryId: study.id });
    clock.minutes(150);
    expect(app.timer.reconcileAll()).toEqual([]);
    expect(app.timer.checkInState(app.timer.running(user.id)!)).toEqual({ kind: 'missed', number: 1, dueAt: s.startAt + 1800 });
    // "Still going" answers everything due so far.
    const answered = app.timer.answerCheckIn(s.id)!;
    expect(answered.checkInsAnswered).toBe(5);
    expect(app.timer.checkInState(answered)).toEqual({ kind: 'none', nextAt: s.startAt + 6 * 1800 });
  });

  it('the come-back question starts a fresh answer window when it is shown', () => {
    const { app, clock, user, study } = withProfile();
    const s = app.timer.start(user.id, { categoryId: study.id });
    clock.minutes(120);
    app.timer.markShown(s.id, 1); // shown on return, 90 minutes after it was due
    expect(app.timer.checkInState(app.timer.running(user.id)!).kind).toBe('missed');
    clock.minutes(30);
    expect(app.timer.reconcileAll()).toEqual([]);
    clock.minutes(1);
    expect(app.timer.reconcileAll()[0]).toMatchObject({ endAt: s.startAt + 1800, endReason: 'unanswered_check_in' });
  });

  it('markShown only moves forward and ignores ended sessions', () => {
    const { app, clock, user, study } = withProfile();
    const s = app.timer.start(user.id, { categoryId: study.id });
    clock.minutes(30);
    app.timer.markShown(s.id, 1);
    const first = app.timer.running(user.id)!;
    clock.minutes(1);
    app.timer.markShown(s.id, 1);
    expect(app.timer.running(user.id)).toEqual(first);
    app.timer.stop(user.id);
    app.timer.markShown(s.id, 2);
    app.timer.markShown('nope', 2);
    expect(app.timer.recent(user.id)[0].session.checkInsShown).toBe(1);
    expect(app.timer.checkInState(app.timer.recent(user.id)[0].session).kind).toBe('none');
  });

  it('unansweredExpired is false for running sessions without a shown check-in', () => {
    const { app, clock, user, study } = withProfile();
    const s = app.timer.start(user.id, { categoryId: study.id });
    clock.minutes(500);
    expect(unansweredExpired(app.timer.running(user.id)!, clock.t)).toBe(false);
    expect(unansweredExpired({ ...s, checkInsShown: 1, checkInShownAt: null }, clock.t)).toBe(true);
    expect(app.timer.answerCheckIn('nope')).toBeUndefined();
  });
});
