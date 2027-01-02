import { randomUUID } from 'node:crypto';
import { expect, test } from '@playwright/test';
import {
  assertLocalSupabase,
  createAdminClient,
  createConfirmedUserAccount,
  signIn,
} from './helpers/auth';

test.beforeAll(() => assertLocalSupabase());

async function createUserWithProfile(tag: string): Promise<{ email: string; handle: string }> {
  const account = await createConfirmedUserAccount(tag);
  const admin = createAdminClient();
  const handle = `${tag}-${randomUUID().slice(0, 6)}`.replace(/[^a-z0-9-]/gi, '').slice(0, 40);
  const { error } = await admin.from('profiles').insert({
    id: account.id,
    handle,
    languages: ['en'],
    area_label: 'Athens',
    locale: 'en',
  });
  if (error) throw error;
  return { email: account.email, handle };
}

test('dev switcher logs out and signs in as selected user', async ({ page }) => {
  const first = await createUserWithProfile('devswitch-one');
  const second = await createUserWithProfile('devswitch-two');
  await signIn(page, first.email);

  const region = page.getByRole('region', { name: 'Development user switcher' });
  await expect(region).toBeVisible({ timeout: 15_000 });
  const trigger = page.getByRole('button', { name: 'Switch development user' });
  await expect(trigger).toContainText(`@${first.handle}`, { timeout: 15_000 });
  await trigger.click();
  await expect(page.getByRole('option', { name: `@${second.handle}` })).toBeVisible();

  await page.getByRole('option', { name: `@${second.handle}` }).click();
  await expect(page).toHaveURL(/\/deck$/, { timeout: 15_000 });
  await expect(page.locator('header').getByText(`@${second.handle}`)).toBeVisible({
    timeout: 15_000,
  });
  await expect(page.getByRole('button', { name: 'Switch development user' })).toContainText(
    `@${second.handle}`,
  );
});
