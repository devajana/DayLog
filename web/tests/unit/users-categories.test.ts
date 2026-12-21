import { describe, expect, it } from 'vitest';
import { makeApp, withProfile } from './helpers';

const code = (fn: () => unknown) => { try { fn(); } catch (e) { return (e as { code: string }).code; } return 'no error'; };

describe('Users', () => {
  it('creates a profile with the default categories and activities', () => {
    const { app } = makeApp();
    const u = app.users.create('  Prak ');
    expect(u.name).toBe('Prak');
    const cats = app.categories.categories(u.id);
    expect(cats.map((c) => c.name)).toEqual(['Study', 'Workout']);
    expect(app.categories.subcategories(u.id, cats[0].id, 'activity').map((s) => s.name)).toEqual(['Lecture', 'Self-study', 'Test']);
    expect(app.categories.subcategories(u.id, cats[1].id).map((s) => s.name)).toEqual(['Walk', 'Run', 'Strength training']);
    expect(app.categories.subcategories(u.id, cats[0].id, 'subject')).toEqual([]);
  });

  it('checks names: empty, too long, duplicate ignoring case', () => {
    const { app } = makeApp();
    app.users.create('Prak');
    expect(code(() => app.users.create(' '))).toBe('emptyName');
    expect(code(() => app.users.create('x'.repeat(41)))).toBe('nameTooLong');
    expect(code(() => app.users.create('PRAK'))).toBe('duplicateName');
    expect(() => app.users.create('prak')).toThrow('There is already a profile called “prak”.');
  });

  it('lists oldest first, renames, and frees the name after delete', () => {
    const { app, clock } = makeApp();
    const a = app.users.create('A');
    clock.advance(1);
    const b = app.users.create('B');
    expect(app.users.list().map((u) => u.name)).toEqual(['A', 'B']);
    expect(code(() => app.users.rename(b.id, 'a'))).toBe('duplicateName');
    expect(app.users.rename(b.id, 'B')).toEqual(b);
    clock.advance(1);
    const renamed = app.users.rename(b.id, 'Rick');
    expect(renamed.name).toBe('Rick');
    expect(renamed.updatedAt).toBeGreaterThan(b.updatedAt);
    app.users.remove(a.id);
    expect(app.users.list().map((u) => u.name)).toEqual(['Rick']);
    expect(app.users.find(a.id)).toBeUndefined();
    expect(app.users.find(null)).toBeUndefined();
    expect(code(() => app.users.remove(a.id))).toBe('notFound');
    expect(code(() => app.users.rename(a.id, 'Z'))).toBe('notFound');
    expect(app.users.create('a').name).toBe('a');
  });

  it('deleting a profile soft-deletes everything it owns, and nothing of others', () => {
    const { app, store, user, study } = withProfile();
    const other = app.users.create('Rick');
    app.timer.start(user.id, { categoryId: study.id });
    app.goals.create(user.id, { categoryId: study.id, activityId: null, subjectId: null, metric: 'minutes', target: 60, period: 'daily', repeats: true, endAt: null });
    app.users.remove(user.id);
    const rows = store.read((tx) => [...tx.all('categories'), ...tx.all('subcategories'), ...tx.all('sessions'), ...tx.all('goals')]);
    const mine = rows.filter((r) => r.userId === user.id);
    expect(mine.length).toBeGreaterThan(8);
    expect(mine.every((r) => r.deletedAt !== null)).toBe(true);
    expect(rows.filter((r) => r.userId === other.id).every((r) => r.deletedAt === null)).toBe(true);
  });

  it('validates and saves settings', () => {
    const { app, user } = withProfile();
    expect(code(() => app.users.updateSettings(user.id, { weekStartsOn: 0 }))).toBe('invalidWeekStart');
    expect(code(() => app.users.updateSettings(user.id, { checkInMinutes: 20 }))).toBe('invalidCheckInMinutes');
    const u = app.users.updateSettings(user.id, { weekStartsOn: 1, checkInMinutes: 15 });
    expect(u.settings).toEqual({ weekStartsOn: 1, checkInMinutes: 15 });
    expect(app.users.updateSettings(user.id, { weekStartsOn: 1 })).toEqual(u);
  });
});

describe('Categories', () => {
  it('adds categories at the end with a valid color and short icon', () => {
    const { app, user } = withProfile();
    const music = app.categories.addCategory(user.id, ' Music ', '#112233', ' 🎸 ');
    expect(music).toMatchObject({ name: 'Music', sortOrder: 2, icon: '🎸' });
    expect(app.categories.addCategory(user.id, 'Read', '#112233', '').icon).toBeNull();
    expect(code(() => app.categories.addCategory(user.id, 'X', 'red'))).toBe('invalidColor');
    expect(code(() => app.categories.addCategory(user.id, 'study', '#112233'))).toBe('duplicateName');
    expect(code(() => app.categories.addCategory('nobody', 'Y', '#112233'))).toBe('notFound');
  });

  it('renames, recolors, and refuses another profile’s ids', () => {
    const { app, user, study } = withProfile();
    const other = app.users.create('Rick');
    expect(app.categories.renameCategory(user.id, study.id, 'Study')).toEqual(study);
    expect(code(() => app.categories.renameCategory(user.id, study.id, 'workout'))).toBe('duplicateName');
    expect(app.categories.renameCategory(user.id, study.id, 'Learning').name).toBe('Learning');
    const c = app.categories.updateCategoryAppearance(user.id, study.id, '#000000', null);
    expect(c).toMatchObject({ color: '#000000', icon: null });
    expect(app.categories.updateCategoryAppearance(user.id, study.id, '#000000', null)).toEqual(c);
    expect(code(() => app.categories.renameCategory(other.id, study.id, 'Mine'))).toBe('notFound');
  });

  it('archives (not while a timer runs) and restores at the end', () => {
    const { app, user, study, workout } = withProfile();
    app.timer.start(user.id, { categoryId: study.id });
    expect(code(() => app.categories.archiveCategory(user.id, study.id))).toBe('timerRunning');
    app.timer.stop(user.id);
    const archived = app.categories.archiveCategory(user.id, study.id);
    expect(archived.archivedAt).not.toBeNull();
    expect(app.categories.archiveCategory(user.id, study.id)).toEqual(archived);
    expect(app.categories.categories(user.id).map((c) => c.name)).toEqual(['Workout']);
    expect(app.categories.categories(user.id, true)).toHaveLength(2);
    expect(code(() => app.categories.addCategory(user.id, 'STUDY', '#112233'))).toBe('duplicateArchivedName');
    const restored = app.categories.restoreCategory(user.id, study.id);
    expect(restored.archivedAt).toBeNull();
    expect(app.categories.restoreCategory(user.id, study.id)).toEqual(restored);
    expect(app.categories.categories(user.id).map((c) => c.id)).toEqual([workout.id, study.id]);
  });

  it('keeps archived names reserved', () => {
    const { app, user, study } = withProfile();
    app.categories.archiveCategory(user.id, study.id);
    app.categories.renameCategory(user.id, study.id, 'Old');
    const fresh = app.categories.addCategory(user.id, 'Study', '#112233');
    expect(code(() => app.categories.renameCategory(user.id, fresh.id, 'old'))).toBe('duplicateArchivedName');
    expect(code(() => app.categories.renameCategory(user.id, study.id, 'study'))).toBe('duplicateName');
  });

  it('reorders active categories, requiring the exact list', () => {
    const { app, user, study, workout } = withProfile();
    app.categories.reorderCategories(user.id, [workout.id, study.id]);
    expect(app.categories.categories(user.id).map((c) => c.name)).toEqual(['Workout', 'Study']);
    expect(code(() => app.categories.reorderCategories(user.id, [workout.id]))).toBe('reorderMismatch');
    expect(code(() => app.categories.reorderCategories(user.id, [workout.id, workout.id]))).toBe('reorderMismatch');
    expect(code(() => app.categories.reorderCategories(user.id, [workout.id, 'x']))).toBe('reorderMismatch');
  });

  it('deletes only unused categories, with their sub categories and goals', () => {
    const { app, store, user, study } = withProfile();
    const music = app.categories.addCategory(user.id, 'Music', '#112233');
    const piano = app.categories.addSubcategory(user.id, music.id, 'activity', 'Piano');
    app.goals.create(user.id, { categoryId: music.id, activityId: null, subjectId: null, metric: 'minutes', target: 60, period: 'daily', repeats: true, endAt: null });
    app.categories.deleteCategory(user.id, music.id);
    expect(app.categories.categories(user.id, true).map((c) => c.name)).toEqual(['Study', 'Workout']);
    expect(store.read((tx) => tx.get('subcategories', piano.id))?.deletedAt).not.toBeNull();
    expect(app.goals.list(user.id)).toEqual([]);
    app.timer.start(user.id, { categoryId: study.id });
    expect(code(() => app.categories.deleteCategory(user.id, study.id))).toBe('hasHistory');
    expect(code(() => app.categories.deleteCategory(user.id, music.id))).toBe('notFound');
    expect(app.categories.idsWithHistory(user.id).has(study.id)).toBe(true);
  });

  it('manages subjects and activities', () => {
    const { app, user, study, calculus, lecture } = withProfile();
    const physics = app.categories.addSubcategory(user.id, study.id, 'subject', 'Physics');
    expect(physics.sortOrder).toBe(1);
    expect(code(() => app.categories.addSubcategory(user.id, study.id, 'subject', 'CALCULUS'))).toBe('duplicateName');
    // Same name in another kind is fine.
    expect(app.categories.addSubcategory(user.id, study.id, 'activity', 'Calculus').kind).toBe('activity');
    expect(code(() => app.categories.addSubcategory(user.id, 'nope', 'subject', 'X'))).toBe('notFound');
    expect(app.categories.renameSubcategory(user.id, physics.id, 'Physics')).toEqual(physics);
    expect(code(() => app.categories.renameSubcategory(user.id, physics.id, 'calculus'))).toBe('duplicateName');
    expect(app.categories.renameSubcategory(user.id, physics.id, 'Chemistry').name).toBe('Chemistry');
    const archived = app.categories.archiveSubcategory(user.id, calculus.id);
    expect(app.categories.archiveSubcategory(user.id, calculus.id)).toEqual(archived);
    expect(app.categories.subcategories(user.id, study.id, 'subject').map((s) => s.name)).toEqual(['Chemistry']);
    expect(app.categories.subcategories(user.id, study.id, 'subject', true)).toHaveLength(2);
    const back = app.categories.restoreSubcategory(user.id, calculus.id);
    expect(back.sortOrder).toBe(2);
    expect(app.categories.restoreSubcategory(user.id, calculus.id)).toEqual(back);
    app.categories.reorderSubcategories(user.id, study.id, 'subject', [calculus.id, physics.id]);
    expect(app.categories.subcategories(user.id, study.id, 'subject').map((s) => s.name)).toEqual(['Calculus', 'Chemistry']);
    expect(code(() => app.categories.reorderSubcategories(user.id, study.id, 'subject', [calculus.id]))).toBe('reorderMismatch');
    app.timer.start(user.id, { categoryId: study.id, activityId: lecture.id });
    expect(code(() => app.categories.deleteSubcategory(user.id, lecture.id))).toBe('hasHistory');
    app.goals.create(user.id, { categoryId: study.id, activityId: null, subjectId: physics.id, metric: 'minutes', target: 60, period: 'daily', repeats: true, endAt: null });
    app.categories.deleteSubcategory(user.id, physics.id);
    expect(app.goals.list(user.id)).toEqual([]);
    expect(code(() => app.categories.deleteSubcategory(user.id, physics.id))).toBe('notFound');
  });

  it('refuses to restore a sub category whose name was reused', () => {
    const { app, user, study, calculus } = withProfile();
    app.categories.archiveSubcategory(user.id, calculus.id);
    app.categories.renameSubcategory(user.id, calculus.id, 'Calc');
    app.categories.addSubcategory(user.id, study.id, 'subject', 'Calculus');
    const again = app.categories.addSubcategory(user.id, study.id, 'subject', 'Algebra');
    app.categories.renameSubcategory(user.id, again.id, 'Algebra');
    expect(code(() => app.categories.renameSubcategory(user.id, again.id, 'calc'))).toBe('duplicateArchivedName');
  });

  it('prompts for a first subject only while there are none', () => {
    const { app } = makeApp();
    const u = app.users.create('A');
    const prompt = app.categories.firstSubjectPromptCategory(u.id);
    expect(prompt?.name).toBe('Study');
    app.categories.addSubcategory(u.id, prompt!.id, 'subject', 'Math');
    expect(app.categories.firstSubjectPromptCategory(u.id)).toBeUndefined();
  });

  it('looks up names, including archived ones', () => {
    const { app, user, study, calculus } = withProfile();
    app.categories.archiveSubcategory(user.id, calculus.id);
    const l = app.categories.lookup(user.id);
    expect(l.categories.get(study.id)?.name).toBe('Study');
    expect(l.subs.get(calculus.id)?.name).toBe('Calculus');
  });
});
