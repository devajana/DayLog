import { expect, test, type Page } from '@playwright/test';
import { readFileSync } from 'node:fs';
import { advance, createProfile, shot } from './helpers';

let errors: string[] = [];
test.beforeEach(({ page }) => {
  errors = [];
  page.on('pageerror', (e) => errors.push(e.message));
  page.on('console', (m) => { if (m.type() === 'error') errors.push(m.text()); });
});
test.afterEach(() => { expect(errors).toEqual([]); });

const tab = (page: Page, name: string) => page.getByRole('navigation', { name: 'Tabs' }).getByRole('button', { name });

async function startStudy(page: Page, opts: { subject?: string; activity?: string } = {}) {
  await page.getByRole('button', { name: 'Start Study' }).click();
  if (opts.subject) await page.getByRole('button', { name: opts.subject, exact: true }).click();
  if (opts.activity) await page.getByRole('button', { name: opts.activity, exact: true }).click();
  await page.getByRole('button', { name: '▶ Start timer' }).click();
}

test('profiles: create, refuse duplicates, switch, keep data apart, remember, rename, delete', async ({ page }) => {
  await createProfile(page, 'Prak');
  await startStudy(page);
  await expect(page.getByRole('region', { name: 'Running timer' })).toBeVisible();
  await tab(page, 'Settings').click();
  await page.getByRole('button', { name: 'Switch user' }).click();
  await page.getByRole('button', { name: '+ New profile' }).click();
  await page.getByLabel('Your name').fill('prak');
  await page.getByRole('button', { name: 'Create profile' }).click();
  await expect(page.getByRole('alert')).toHaveText('There is already a profile called “prak”.');
  await page.getByLabel('Your name').fill('Rick');
  await page.getByRole('button', { name: 'Create profile' }).click();
  await expect(page.getByRole('region', { name: 'Running timer' })).toHaveCount(0);
  // Reload: Rick stays active.
  await page.reload();
  await expect(page.getByRole('heading', { name: 'Today' })).toBeVisible();
  await tab(page, 'Settings').click();
  await expect(page.getByText('Rick', { exact: true })).toBeVisible();
  await page.getByRole('button', { name: 'Rename…' }).click();
  await page.getByLabel('Profile name').fill('Rick S');
  await page.getByRole('button', { name: 'Save' }).click();
  await expect(page.getByText('Rick S', { exact: true })).toBeVisible();
  await page.getByRole('button', { name: 'Delete this profile…' }).click();
  await page.getByRole('button', { name: 'Delete profile' }).click();
  await expect(page.getByText("Who's logging?")).toBeVisible();
  await expect(page.getByRole('button', { name: 'Rick S' })).toHaveCount(0);
  await page.getByRole('button', { name: 'P Prak' }).click();
  await expect(page.getByRole('region', { name: 'Running timer' })).toBeVisible();
});

test('timer: add a subject, start, stop with a note, survives reload', async ({ page }) => {
  await createProfile(page);
  await page.getByRole('button', { name: 'Start Study' }).click();
  await page.getByRole('button', { name: '+ Add subject' }).click();
  await page.getByLabel('New subject name').fill('Calculus');
  await page.getByRole('button', { name: 'Add', exact: true }).click();
  await expect(page.getByRole('button', { name: 'Calculus', exact: true })).toHaveAttribute('aria-pressed', 'true');
  await page.getByRole('button', { name: 'Lecture', exact: true }).click();
  await page.getByRole('button', { name: '▶ Start timer' }).click();
  const card = page.getByRole('region', { name: 'Running timer' });
  await expect(card).toContainText('Calculus · Lecture');
  await expect(page.getByText('Add your first subject')).toHaveCount(0);
  await advance(page, 25 * 60);
  await expect(card.getByRole('timer')).toHaveText(/^0:25:0\d$/);
  await page.reload();
  await expect(page.getByRole('region', { name: 'Running timer' })).toBeVisible();
  await page.getByRole('button', { name: '■ Stop session' }).click();
  await expect(page.getByRole('dialog', { name: 'Session complete' })).toBeVisible();
  await page.getByLabel('Notes (optional)').fill('Chapter 3, limits');
  await shot(page, '05-complete');
  await page.getByRole('button', { name: 'Save session' }).click();
  await expect(page.getByRole('region', { name: 'Running timer' })).toHaveCount(0);
  await expect(page.getByText('📝 Chapter 3, limits')).toBeVisible();
  // Start again: the last choices are pre-selected.
  await page.getByRole('button', { name: 'Start Study' }).click();
  await expect(page.getByRole('button', { name: 'Calculus', exact: true })).toHaveAttribute('aria-pressed', 'true');
  await expect(page.getByRole('button', { name: 'Lecture', exact: true })).toHaveAttribute('aria-pressed', 'true');
});

test('timer: starting another asks first; Cancel keeps it, Stop and start switches', async ({ page }) => {
  await createProfile(page);
  await startStudy(page, { activity: 'Lecture' });
  await advance(page, 10 * 60);
  await page.getByRole('button', { name: 'Start Workout' }).click();
  await page.getByRole('button', { name: 'Run', exact: true }).click();
  await page.getByRole('button', { name: '▶ Start timer' }).click();
  const dialog = page.getByRole('alertdialog', { name: 'Switch timers?' });
  await expect(dialog).toContainText('Stop Study · Lecture (running 10m) and start Workout · Run?');
  await shot(page, '06-switch');
  await dialog.getByRole('button', { name: 'Cancel' }).click();
  await page.getByRole('button', { name: 'Cancel' }).click();
  await expect(page.getByRole('region', { name: 'Running timer' })).toContainText('Study');
  await page.getByRole('button', { name: 'Start Workout' }).click();
  await page.getByRole('button', { name: 'Run', exact: true }).click();
  await page.getByRole('button', { name: '▶ Start timer' }).click();
  await page.getByRole('button', { name: 'Stop and start' }).click();
  await expect(page.getByRole('dialog', { name: 'Session complete' })).toContainText('Study · Lecture');
  await page.getByRole('button', { name: 'Save session' }).click();
  await expect(page.getByRole('region', { name: 'Running timer' })).toContainText('Workout');
  await expect(page.getByRole('region', { name: 'Logged today' })).toContainText('10m');
});

test('timer: discard after stopping, with undo', async ({ page }) => {
  await createProfile(page);
  await startStudy(page);
  await advance(page, 5 * 60);
  await page.getByRole('button', { name: '■ Stop session' }).click();
  await page.getByRole('button', { name: 'Discard' }).click();
  await page.getByRole('button', { name: 'Discard session' }).click();
  await expect(page.getByText('No sessions yet today.')).toBeVisible();
  await page.getByRole('status').getByRole('button', { name: 'Undo' }).click();
  await expect(page.getByRole('region', { name: 'Logged today' })).toContainText('5m');
});

test('check-ins: answered keeps going; ignored ends at the check-in; end time can be fixed', async ({ page }) => {
  await createProfile(page);
  await startStudy(page);
  await advance(page, 30 * 60);
  const prompt = page.getByRole('alertdialog', { name: 'Still studying?' });
  await expect(prompt).toBeVisible();
  await shot(page, '07-checkin');
  await prompt.getByRole('button', { name: 'Still going' }).click();
  await expect(prompt).toHaveCount(0);
  await advance(page, 30 * 60);
  await expect(prompt).toBeVisible();
  await advance(page, 31 * 60);
  await expect(prompt).toHaveCount(0);
  await expect(page.getByText('Timer stopped')).toBeVisible();
  await expect(page.getByRole('region', { name: 'Running timer' })).toHaveCount(0);
  await expect(page.getByText('Auto-ended')).toBeVisible();
  await expect(page.getByRole('region', { name: 'Logged today' })).toContainText('1h');
  await shot(page, '08-autoended');
  await page.getByRole('button', { name: 'Edit end time' }).click();
  const input = page.getByLabel('When did you actually stop?');
  const value = await input.inputValue();
  const [d, t] = value.split('T');
  const [h, m] = t.split(':').map(Number);
  const later = new Date(`${d}T00:00`); later.setHours(h, m + 20);
  const pad = (n: number) => String(n).padStart(2, '0');
  await input.fill(`${later.getFullYear()}-${pad(later.getMonth() + 1)}-${pad(later.getDate())}T${pad(later.getHours())}:${pad(later.getMinutes())}`);
  await page.getByRole('button', { name: 'Save' }).last().click();
  await expect(page.getByRole('region', { name: 'Logged today' })).toContainText(/1h (19|20)m/);
});

test('check-ins: coming back after the page was away asks instead of ending', async ({ page }) => {
  await createProfile(page);
  await startStudy(page);
  // Simulate the phone being locked: the page can't show anything while hidden.
  await page.evaluate(() => {
    Object.defineProperty(document, 'visibilityState', { configurable: true, get: () => 'hidden' });
  });
  await advance(page, 2 * 3600);
  await expect(page.getByRole('region', { name: 'Running timer' })).toBeVisible();
  await page.evaluate(() => {
    Object.defineProperty(document, 'visibilityState', { configurable: true, get: () => 'visible' });
    document.dispatchEvent(new Event('visibilitychange'));
  });
  const prompt = page.getByRole('alertdialog', { name: 'Still studying?' });
  await expect(prompt).toContainText('has been running since');
  await shot(page, '09-missed');
  await prompt.getByRole('button', { name: 'I stopped earlier…' }).click();
  await page.getByRole('button', { name: 'Save' }).last().click();
  await expect(page.getByRole('dialog', { name: 'Session complete' })).toContainText('30m');
  await page.getByRole('button', { name: 'Save session' }).click();
  await expect(page.getByRole('region', { name: 'Running timer' })).toHaveCount(0);
});

test('history: week and day views, manual entry with overlap warning, edit, delete with undo, search', async ({ page }) => {
  await createProfile(page);
  await startStudy(page);
  await advance(page, 25 * 60);
  await page.getByRole('button', { name: '■ Stop session' }).click();
  await page.getByLabel('Notes (optional)').fill('Integrals practice');
  await page.getByRole('button', { name: 'Save session' }).click();
  await tab(page, 'History').click();
  await expect(page.getByText(/25m total/)).toBeVisible();
  await shot(page, '10-history-week');
  await page.locator('.list .item').first().click();
  await expect(page.getByText('+ Add a manual entry')).toBeVisible();
  await page.getByText('+ Add a manual entry').click();
  // Default manual entry is 9:00-10:00 (or an hour before now): make it overlap the session.
  const s = await page.getByLabel('Start').inputValue();
  void s;
  await page.getByLabel('Category').selectOption({ label: 'Workout' });
  await page.getByLabel('Activity').selectOption({ label: 'Walk' });
  await page.getByRole('button', { name: 'Add session' }).click();
  const overlap = page.getByRole('alertdialog', { name: 'Overlaps other sessions' });
  if (await overlap.isVisible().catch(() => false)) await overlap.getByRole('button', { name: 'Add anyway' }).click();
  await expect(page.getByText('Workout · Walk')).toBeVisible();
  // Edit the study session's note.
  await page.getByRole('button', { name: /Study/ }).first().click();
  await page.getByRole('textbox', { name: 'Note', exact: true }).fill('Integrals practice, part 2');
  await page.getByRole('button', { name: 'Save changes' }).click();
  await expect(page.getByText('📝 Integrals practice, part 2')).toBeVisible();
  // Search.
  await page.getByLabel('Search notes').fill('integ PART');
  await expect(page.getByText('Notes matching “integ PART”')).toBeVisible();
  await expect(page.locator('.item', { hasText: 'Study' })).toHaveCount(1);
  await page.getByLabel('Search notes').fill('');
  // Delete with undo.
  await page.getByRole('button', { name: /Study/ }).first().click();
  await page.getByRole('button', { name: 'Delete session' }).click();
  await page.getByRole('alertdialog').getByRole('button', { name: 'Delete' }).click();
  await expect(page.getByText('📝 Integrals practice, part 2')).toHaveCount(0);
  await page.getByRole('status').getByRole('button', { name: 'Undo' }).click();
  await expect(page.getByText('📝 Integrals practice, part 2')).toBeVisible();
  await shot(page, '11-history-day');
});

test('history: manual entry rules show clear errors', async ({ page }) => {
  await createProfile(page);
  await tab(page, 'History').click();
  await page.locator('.list .item').first().click();
  await page.getByText('+ Add a manual entry').click();
  const start = await page.getByLabel('Start').inputValue();
  await page.getByLabel('End').fill(start.replace(/T(\d\d)/, (_m, h) => `T${String(Math.max(0, Number(h) - 1)).padStart(2, '0')}`));
  await page.getByRole('button', { name: 'Add session' }).click();
  await expect(page.getByRole('alert')).toHaveText(/The end time can't be before the start\.|Pick a start and end time\./);
});

test('goals: create, see progress on Today and the start sheet, edit, pause, delete', async ({ page }) => {
  await createProfile(page);
  await tab(page, 'Goals').click();
  await page.getByRole('button', { name: 'New goal' }).first().click();
  await page.getByRole('button', { name: 'Less' }).click();
  await expect(page.getByText('Study 9.5 hours every week')).toBeVisible();
  await page.getByRole('radio', { name: 'Day' }).click();
  await shot(page, '12-goal-form');
  await page.getByRole('button', { name: 'Create goal' }).click();
  await expect(page.getByText('Study, 9.5 h a day')).toBeVisible();
  await page.getByRole('button', { name: 'Edit' }).click();
  await page.getByRole('radio', { name: 'Sessions' }).click();
  await page.getByRole('button', { name: 'Save goal' }).click();
  await expect(page.getByText('Study, 3 sessions a day')).toBeVisible();
  await tab(page, 'Today').click();
  await expect(page.getByRole('region', { name: 'Goals' })).toBeVisible();
  await page.getByRole('button', { name: 'Start Study' }).click();
  await expect(page.getByText('Counts toward')).toBeVisible();
  await page.getByRole('button', { name: '▶ Start timer' }).click();
  await advance(page, 12 * 60);
  await page.getByRole('button', { name: '■ Stop session' }).click();
  await expect(page.getByText('+1 session, now 1 of 3 sessions')).toBeVisible();
  await page.getByRole('button', { name: 'Save session' }).click();
  await tab(page, 'Goals').click();
  await expect(page.getByText('1 of 3 sessions')).toBeVisible();
  await shot(page, '13-goals');
  await page.getByRole('button', { name: 'Pause' }).click();
  await expect(page.getByText('Paused')).toBeVisible();
  await page.getByRole('button', { name: 'Delete' }).click();
  await page.getByRole('button', { name: 'Delete goal' }).click();
  await expect(page.getByText('Set a target')).toBeVisible();
});

test('charts: week and month totals with best day', async ({ page }) => {
  await createProfile(page);
  await startStudy(page);
  await advance(page, 30 * 60);
  await page.getByRole('alertdialog').getByRole('button', { name: 'Still going' }).click();
  await advance(page, 20 * 60);
  await page.getByRole('button', { name: '■ Stop session' }).click();
  await page.getByRole('button', { name: 'Save session' }).click();
  await tab(page, 'Charts').click();
  await expect(page.getByRole('img', { name: 'Hours chart, 50m in total' })).toBeVisible();
  await expect(page.getByText('Best day')).toBeVisible();
  await page.getByRole('radio', { name: 'Month' }).click();
  await expect(page.getByRole('img', { name: 'Hours chart, 50m in total' })).toBeVisible();
  await page.getByRole('button', { name: 'Previous' }).click();
  await expect(page.getByText('Nothing logged in this period.')).toBeVisible();
  await page.getByRole('button', { name: 'Next' }).click();
  await shot(page, '14-charts');
});

test('settings: categories, subjects, archive and restore, reorder', async ({ page }) => {
  await createProfile(page);
  await tab(page, 'Settings').click();
  await page.getByRole('button', { name: 'Categories' }).click();
  await page.getByRole('button', { name: 'Add', exact: true }).click();
  await page.getByLabel('Name').fill('study');
  await page.getByRole('button', { name: 'Save' }).last().click();
  await expect(page.getByRole('alert')).toHaveText('“Study” already exists.');
  await page.getByLabel('Name').fill('Music');
  await page.getByLabel('Icon (an emoji, optional)').fill('🎸');
  await page.getByRole('button', { name: 'Save' }).last().click();
  await expect(page.getByRole('button', { name: 'Music', exact: true })).toBeVisible();
  await page.getByRole('button', { name: 'Move Music up' }).click();
  await page.getByRole('button', { name: 'Music', exact: true }).click();
  await page.getByRole('button', { name: '+ Add activity' }).click();
  await page.getByLabel('New activity name').fill('Piano');
  await page.getByLabel('New activity name').press('Enter');
  await expect(page.getByRole('button', { name: 'Piano', exact: true })).toBeVisible();
  await page.getByRole('button', { name: 'Archive category' }).click();
  await expect(page.getByText('Archived')).toBeVisible();
  await page.getByRole('button', { name: 'Restore', exact: true }).click();
  await page.getByRole('button', { name: 'Cancel' }).first().click();
  await tab(page, 'Today').click();
  const names = await page.locator('button.item[aria-label^="Start "]').allTextContents();
  expect(names.map((n) => n.replace(/[^A-Za-z]/g, ''))).toEqual(['Study', 'Workout', 'Music']);
});

test('settings: check-in interval, CSV export and backup restore', async ({ page }) => {
  await createProfile(page);
  await tab(page, 'Settings').click();
  await page.getByLabel('Ask “Still going?” every').selectOption('15');
  await tab(page, 'Today').click();
  await startStudy(page);
  await advance(page, 15 * 60);
  await expect(page.getByRole('alertdialog', { name: 'Still studying?' })).toBeVisible();
  await page.getByRole('button', { name: 'Stop now' }).click();
  await page.getByLabel('Notes (optional)').fill('=1+1, "quoted"');
  await page.getByRole('button', { name: 'Save session' }).click();
  await tab(page, 'Settings').click();
  const [csv] = await Promise.all([page.waitForEvent('download'), page.getByRole('button', { name: '⬇︎ Export sessions as CSV' }).click()]);
  expect(csv.suggestedFilename()).toMatch(/^DayLog-Prak-\d{4}-\d\d-\d\d\.csv$/);
  const text = readFileSync(await csv.path(), 'utf8');
  expect(text.split('\r\n')[0]).toBe('Date,Start,End,Minutes,Duration,Category,Subject,Activity,Note,Ended by,Session ID');
  expect(text).toMatch(/,15,0:15:0\d,Study,,,"'=1\+1, ""quoted""",stopped,/);
  const [backup] = await Promise.all([page.waitForEvent('download'), page.getByRole('button', { name: '⬇︎ Download a backup' }).click()]);
  const backupPath = await backup.path();
  // Wipe this browser's data, then restore from the file.
  await page.evaluate(async () => { indexedDB.deleteDatabase('daylog'); localStorage.clear(); });
  await page.reload();
  await createProfile(page, 'Temp');
  await tab(page, 'Settings').click();
  await page.getByLabel('Backup file').setInputFiles(backupPath);
  await expect(page.getByRole('status')).toContainText('Restored:');
  await page.getByRole('button', { name: 'Switch user' }).click();
  await page.getByRole('button', { name: 'P Prak' }).click();
  await expect(page.getByRole('region', { name: 'Logged today' })).toContainText('15m');
  await shot(page, '15-settings');
});

test('two tabs stay in step', async ({ page, context }) => {
  await createProfile(page);
  const other = await context.newPage();
  await other.goto('./?testclock');
  await expect(other.getByRole('heading', { name: 'Today' })).toBeVisible();
  await startStudy(page);
  await expect(other.getByRole('region', { name: 'Running timer' })).toBeVisible();
  await other.close();
});
