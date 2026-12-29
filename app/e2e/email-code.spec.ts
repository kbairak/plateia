import { expect, test } from '@playwright/test';
import {
  assertLocalSupabase,
  completeOnboarding,
  createConfirmedUser,
  signIn,
} from './helpers/auth';

test.beforeAll(() => assertLocalSupabase());

const MAILPIT = 'http://127.0.0.1:54324';

interface MailpitMessage {
  ID: string;
  To?: Array<{ Address?: string }>;
}

/** Poll Mailpit for the newest message addressed to `email` and pull the code out. */
async function latestCodeFor(email: string): Promise<string> {
  for (let attempt = 0; attempt < 40; attempt++) {
    const list = (await (await fetch(`${MAILPIT}/api/v1/messages`)).json()) as { messages?: MailpitMessage[] };
    const messages = list.messages ?? [];
    const mine = messages.find((m) => (m.To ?? []).some((t) => t.Address === email));
    if (mine) {
      const full = (await (await fetch(`${MAILPIT}/api/v1/message/${mine.ID}`)).json()) as {
        HTML?: string;
        Text?: string;
      };
      const body = full.HTML ?? full.Text ?? '';
      const match = body.match(/>\s*(\d{6})\s*</) ?? body.match(/\b(\d{6})\b/);
      if (match) return match[1];
    }
    await new Promise((resolve) => setTimeout(resolve, 250));
  }
  throw new Error(`no sign-in code email arrived for ${email}`);
}

test('signs in with an emailed code — the email carries no link', async ({ page }) => {
  const email = `code-${Date.now()}@example.com`;

  await page.goto('/login');
  await page.getByPlaceholder('you@example.com').fill(email);
  await page.getByRole('button', { name: 'Email me a code' }).click();

  // Moving to the code step is the only thing that happens — no redirect.
  await expect(page.getByPlaceholder('6-digit code')).toBeVisible();

  const code = await latestCodeFor(email);
  expect(code).toMatch(/^\d{6}$/);

  await page.getByPlaceholder('6-digit code').fill(code);
  await page.getByRole('button', { name: 'Sign in' }).click();

  // A brand-new account lands in onboarding, i.e. the session was established
  // in this browser context rather than in whatever opened the email.
  await expect(page).toHaveURL(/onboarding/, { timeout: 15_000 });

  // …and the display name is prefilled from the email's local part.
  await expect(page.getByLabel('Display name')).toHaveValue(email.split('@')[0]);
});

test('reopening the login page keeps the pending email and code step', async ({ page }) => {
  const email = `code-resume-${Date.now()}@example.com`;

  await page.goto('/login');
  await page.getByPlaceholder('you@example.com').fill(email);
  await page.getByRole('button', { name: 'Email me a code' }).click();
  await expect(page.getByPlaceholder('6-digit code')).toBeVisible();

  // Leaving and returning to the app (same browser context) should not force a
  // new email or a second code email.
  await page.reload();
  await expect(page.getByPlaceholder('6-digit code')).toBeVisible();
  await expect(page.getByText(`We emailed a code to ${email}`)).toBeVisible();

  const code = await latestCodeFor(email);
  await page.getByPlaceholder('6-digit code').fill(code);
  await page.getByRole('button', { name: 'Sign in' }).click();
  await expect(page).toHaveURL(/onboarding/, { timeout: 15_000 });
});

test('an existing account skips onboarding after code sign-in', async ({ page }) => {
  const email = await createConfirmedUser('code-existing');
  await signIn(page, email);
  await completeOnboarding(page, 'existing', 'Exarchia');
  await page.getByRole('link', { name: 'Settings' }).click();
  await page.getByRole('button', { name: 'Sign out' }).click();
  await expect(page).toHaveURL(/\/login/);

  await page.getByPlaceholder('you@example.com').fill(email);
  await page.getByRole('button', { name: 'Email me a code' }).click();
  await expect(page.getByPlaceholder('6-digit code')).toBeVisible();
  const code = await latestCodeFor(email);
  await page.getByPlaceholder('6-digit code').fill(code);
  await page.getByRole('button', { name: 'Sign in' }).click();

  await expect(page).toHaveURL(/\/deck/, { timeout: 15_000 });
  await expect(page.getByRole('heading', { name: 'Welcome' })).toHaveCount(0);
});

test('a wrong code is rejected and leaves you on the code step', async ({ page }) => {
  const email = `code-bad-${Date.now()}@example.com`;

  await page.goto('/login');
  await page.getByPlaceholder('you@example.com').fill(email);
  await page.getByRole('button', { name: 'Email me a code' }).click();
  await expect(page.getByPlaceholder('6-digit code')).toBeVisible();

  await page.getByPlaceholder('6-digit code').fill('000000');
  await page.getByRole('button', { name: 'Sign in' }).click();

  await expect(page.getByText(/wrong or has expired/)).toBeVisible({ timeout: 15_000 });
  await expect(page.getByPlaceholder('6-digit code')).toBeVisible();
});
