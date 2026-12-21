import { DayLog } from '../../src/core/app';
import { MemoryPersistence, Store } from '../../src/core/store';

/** Seconds for a local wall-clock time in the test time zone. */
export const at = (y: number, mo: number, d: number, h = 0, mi = 0, s = 0) => Math.floor(new Date(y, mo - 1, d, h, mi, s).getTime() / 1000);

export class TestClock {
  constructor(public t: number) {}
  now = () => this.t;
  advance(seconds: number) { this.t += seconds; }
  minutes(m: number) { this.t += m * 60; }
}

export function makeApp(start = at(2026, 3, 2, 9)) {
  const persistence = new MemoryPersistence();
  const store = new Store(persistence);
  const clock = new TestClock(start);
  const app = new DayLog(store, clock.now);
  return { app, store, clock, persistence };
}

/** A profile with Study (plus a Calculus subject) and Workout. */
export function withProfile(start?: number) {
  const ctx = makeApp(start);
  const user = ctx.app.users.create('Prak');
  const [study, workout] = ctx.app.categories.categories(user.id);
  const calculus = ctx.app.categories.addSubcategory(user.id, study.id, 'subject', 'Calculus');
  const acts = (c: string) => ctx.app.categories.subcategories(user.id, c, 'activity');
  const [lecture, selfStudy, test] = acts(study.id);
  const [walk, run, strength] = acts(workout.id);
  return { ...ctx, user, study, workout, calculus, lecture, selfStudy, test, walk, run, strength };
}
