import { expect, test } from '@playwright/test';
import {
  assertLocalSupabase,
  completeOnboarding,
  createConfirmedUser,
  signIn,
} from './helpers/auth';
import { deletePushRows, pushRowsFor, stubPushApis } from './helpers/push';

test.beforeAll(() => assertLocalSupabase());

test('settings toggle and sign-out manage the push subscription row', async ({ page }) => {
  const endpoint = `https://push.test/e2e-${Date.now()}`;
  await deletePushRows(endpoint);
  await stubPushApis(page, endpoint);

  const email = await createConfirmedUser('push');
  await signIn(page, email);
  await completeOnboarding(page, 'pia', 'Exarchia');
  await page.getByRole('link', { name: 'Settings' }).click();

  const toggle = page.getByRole('button', { name: 'Message notifications' });
  await expect(toggle).toBeEnabled();
  await toggle.click();
  await expect.poll(async () => (await pushRowsFor(endpoint)).length).toBe(1);
  await expect(toggle).toHaveAttribute('aria-pressed', 'true');

  await toggle.click();
  await expect.poll(async () => (await pushRowsFor(endpoint)).length).toBe(0);
  await expect(toggle).toHaveAttribute('aria-pressed', 'false');

  await toggle.click();
  await expect.poll(async () => (await pushRowsFor(endpoint)).length).toBe(1);
  await page.getByRole('button', { name: 'Sign out' }).click();
  await expect(page).toHaveURL(/\/login/);
  await expect.poll(async () => (await pushRowsFor(endpoint)).length).toBe(0);
});
