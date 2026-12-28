import { expect, test } from '@playwright/test';
import { assertLocalSupabase, completeOnboarding, createConfirmedUser, signIn } from './helpers/auth';

test.beforeAll(() => assertLocalSupabase());

test('settings edits handle and area through the geocoded location field', async ({ page }) => {
  const email = await createConfirmedUser('settings');
  await signIn(page, email);
  await completeOnboarding(page, 'nina', 'Exarchia');

  await page.getByRole('link', { name: 'Settings' }).click();

  // The area field is the same geocoded one used by onboarding and the composer.
  const area = page.getByPlaceholder(/Exarchia/);
  await expect(area).toBeVisible();
  await expect(area).toHaveValue('Exarchia');

  await page.getByLabel('Display name').fill('nina2');
  await area.fill('Kolonaki');
  await page.getByRole('button', { name: 'Save' }).click();
  await expect(page.getByText('Saved.')).toBeVisible();

  // Both changes survive a reload, i.e. they were actually persisted.
  await page.reload();
  await expect(page.getByLabel('Display name')).toHaveValue('nina2');
  await expect(page.getByPlaceholder(/Exarchia/)).toHaveValue('Kolonaki');
});
