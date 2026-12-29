import { expect, test } from '@playwright/test';
import { assertLocalSupabase, completeOnboarding, createConfirmedUser, signIn } from './helpers/auth';

test.beforeAll(() => assertLocalSupabase());

test('mobile browser suggests installing the PWA and remembers dismissal', async ({ page }) => {
  const email = await createConfirmedUser('install-prompt');
  await signIn(page, email);
  await page.evaluate(() => window.localStorage.removeItem('plateia.installPrompt.dismissedAt'));
  await completeOnboarding(page, 'lena', 'Exarchia');

  const dialog = page.getByRole('dialog');
  await expect(dialog).toContainText('Install Plateia');
  await expect(dialog).toContainText('browser menu');
  await page.getByRole('button', { name: 'Got it' }).click();
  await expect(dialog).toHaveCount(0);

  const dismissedAt = await page.evaluate(() =>
    window.localStorage.getItem('plateia.installPrompt.dismissedAt'),
  );
  expect(dismissedAt).toMatch(/^\d+$/);

  await page.reload();
  await expect(page.getByRole('dialog')).toHaveCount(0);
});
