import { expect, type Page } from '@playwright/test';

export async function createProfile(page: Page, name = 'Prak') {
  await page.goto('./?testclock');
  await page.getByLabel('Your name').fill(name);
  await page.getByRole('button', { name: 'Create profile' }).click();
  await expect(page.getByRole('heading', { name: 'Today' })).toBeVisible();
}

/** Moves the page's clock forward and lets the 1-second tick run. */
export async function advance(page: Page, seconds: number) {
  await page.evaluate((s) => (window as unknown as { daylogTest: { advance: (n: number) => void } }).daylogTest.advance(s), seconds);
  await page.waitForTimeout(1200);
}

export async function shot(page: Page, name: string) {
  await page.screenshot({ path: `test-results/screens/${name}.png` });
}
