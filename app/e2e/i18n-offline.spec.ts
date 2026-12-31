import { expect, test, type Page } from '@playwright/test';
import { assertLocalSupabase, createConfirmedUser, mockGeocodeSuccess, resolveLocation } from './helpers/auth';

test.beforeAll(() => assertLocalSupabase());

const MAILPIT = 'http://127.0.0.1:54324';

interface MailpitMessage {
  ID: string;
  To?: Array<{ Address?: string }>;
}

async function latestCodeFor(email: string): Promise<string> {
  for (let attempt = 0; attempt < 40; attempt++) {
    const list = (await (await fetch(`${MAILPIT}/api/v1/messages`)).json()) as {
      messages?: MailpitMessage[];
    };
    const mine = (list.messages ?? []).find((message) =>
      (message.To ?? []).some((to) => to.Address === email),
    );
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

async function signInWithCode(page: Page, email: string): Promise<void> {
  await page.goto('/login');
  await page.getByPlaceholder('you@example.com').fill(email);
  await page.getByRole('button', { name: 'Email me a code' }).click();
  await expect(page.getByPlaceholder('6-digit code')).toBeVisible();
  const code = await latestCodeFor(email);
  await page.getByPlaceholder('6-digit code').fill(code);
  await page.getByRole('button', { name: 'Sign in' }).click();
  await page.waitForURL('**/onboarding', { timeout: 15_000 });
}

test('built PWA keeps the localized app shell available offline after switching language', async ({
  page,
  context,
}) => {
  const email = await createConfirmedUser('offline-i18n');
  await context.addInitScript(() => {
    window.localStorage.setItem('plateia.swipeHelpSeen', '1');
    window.localStorage.setItem('plateia.installPrompt.dismissedAt', String(Date.now()));
  });

  await signInWithCode(page, email);
  await mockGeocodeSuccess(page);
  await page.getByLabel('Display name').fill('offline-user');
  await page.getByPlaceholder(/Exarchia/).fill('Exarchia');
  await resolveLocation(page);
  await page.getByRole('button', { name: 'Enter the square' }).click();
  await page.waitForURL('**/deck', { timeout: 15_000 });

  await page.getByRole('link', { name: 'Settings' }).click();
  await page.getByRole('button', { name: 'Ελληνικά' }).click();
  await expect(page.locator('html')).toHaveAttribute('lang', 'el');

  await page.evaluate(async () => {
    await navigator.serviceWorker.ready;
    if (!navigator.serviceWorker.controller) {
      await new Promise<void>((resolve) => {
        navigator.serviceWorker.addEventListener('controllerchange', () => resolve(), { once: true });
      });
    }
  });

  await context.setOffline(true);
  try {
    await page.reload();
    await expect(page.locator('html')).toHaveAttribute('lang', 'el');
    // The cached shell renders localized copy from the bundled catalog offline.
    await expect(page.getByText('Καλώς ήρθατε')).toBeVisible();
    await expect(page.getByRole('button', { name: 'Εντοπισμός περιοχής' })).toBeVisible();
  } finally {
    await context.setOffline(false);
  }
});
