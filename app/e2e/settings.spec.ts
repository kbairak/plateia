import { expect, test } from '@playwright/test';
import {
  assertLocalSupabase,
  completeOnboarding,
  createConfirmedUser,
  resolveLocation,
  signIn,
} from './helpers/auth';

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
  await resolveLocation(page);
  await page.getByRole('button', { name: 'Save' }).click();
  await expect(page.getByText('Saved.')).toBeVisible();

  // Both changes survive a reload, i.e. they were actually persisted.
  await page.reload();
  await expect(page.getByLabel('Display name')).toHaveValue('nina2');
  await expect(page.getByPlaceholder(/Exarchia/)).toHaveValue('Kolonaki');
});

test('delete my account is red, confirms, and signs out after deletion', async ({ page }) => {
  const email = await createConfirmedUser('delete-account');
  await signIn(page, email);
  await completeOnboarding(page, 'deleter', 'Exarchia');
  await page.getByRole('link', { name: 'Settings' }).click();

  const deleteTrigger = page.getByRole('button', { name: 'Delete my account' });
  await expect(deleteTrigger).toHaveClass(/bg-red-700/);
  await deleteTrigger.click();

  const dialog = page.getByRole('dialog');
  await expect(dialog).toContainText('Delete your account?');
  await dialog.getByRole('button', { name: 'Cancel' }).click();
  await expect(dialog).toHaveCount(0);
  await expect(page).toHaveURL(/settings/);

  await deleteTrigger.click();
  await page.getByRole('dialog').getByRole('button', { name: 'Delete account' }).click();
  await expect(page).toHaveURL(/\/login/);
  await page.goto('/deck');
  await expect(page).toHaveURL(/\/login/);
});
