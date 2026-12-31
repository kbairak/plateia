import { expect, test } from '@playwright/test';
import { assertLocalSupabase, createConfirmedUser, signIn } from './helpers/auth';

test.beforeAll(() => assertLocalSupabase());

test('onboarding warns but still continues when the area cannot be pinned', async ({ page }) => {
  const email = await createConfirmedUser('onboarding-geocode-fail');
  await signIn(page, email);
  await page.waitForURL('**/onboarding', { timeout: 15_000 });

  const headers = {
    'access-control-allow-origin': '*',
    'access-control-allow-headers': 'authorization, x-client-info, apikey, content-type',
    'access-control-allow-methods': 'POST, OPTIONS',
  };
  await page.route('**/functions/v1/geocode', async (route) => {
    if (route.request().method() === 'OPTIONS') {
      await route.fulfill({ status: 204, headers });
      return;
    }
    await route.fulfill({
      status: 503,
      headers: { ...headers, 'content-type': 'application/json' },
      body: JSON.stringify({ error: 'geocoding_unavailable' }),
    });
  });

  await page.getByLabel('Display name').fill('offline-area');
  await page.getByPlaceholder(/Exarchia/).fill('Patras');
  await page.getByRole('button', { name: 'Resolve location' }).click();

  await expect(page.getByText("We couldn't pin your area.")).toBeVisible();
  await expect(page.getByRole('button', { name: 'Enter the square' })).toBeEnabled();
  await page.getByRole('button', { name: 'Enter the square' }).click();
  await page.waitForURL('**/deck', { timeout: 15_000 });
});
