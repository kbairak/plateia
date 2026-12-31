import { expect, test } from '@playwright/test';
import {
  assertLocalSupabase,
  completeOnboarding,
  createAdminClient,
  createConfirmedUser,
  mockGeocodeSuccess,
  resolveLocation,
  signIn,
} from './helpers/auth';

test.beforeAll(() => assertLocalSupabase());

async function profileFor(email: string) {
  const admin = createAdminClient();
  const { data: users, error: userError } = await admin.auth.admin.listUsers();
  if (userError) throw userError;
  const user = users.users.find((candidate) => candidate.email === email);
  if (!user) throw new Error(`no user for ${email}`);
  const { data, error } = await admin
    .from('profiles')
    .select('locale, languages, handle')
    .eq('id', user.id)
    .single();
  if (error) throw error;
  return data as { locale: string | null; languages: string[]; handle: string };
}

test.describe('Greek browser defaults', () => {
  test.use({ locale: 'el-GR' });

  test('logged-out login follows the browser language and sets html lang', async ({ page }) => {
    await page.goto('/login');
    await expect(page.locator('html')).toHaveAttribute('lang', 'el');
    await expect(page.getByPlaceholder('you@example.com')).toBeVisible();
    await expect(page.getByRole('button', { name: 'Στείλε μου κωδικό' })).toBeVisible();
  });

  test('onboarding has no language picker and seeds profile locale from the device/browser', async ({
    page,
  }) => {
    const email = await createConfirmedUser('i18n-onboarding');
    await signIn(page, email);
    await page.waitForURL('**/onboarding', { timeout: 15_000 });
    await expect(page.locator('html')).toHaveAttribute('lang', 'el');

    await expect(page.getByRole('group', { name: 'Γλώσσα διεπαφής' })).toHaveCount(0);
    await mockGeocodeSuccess(page);
    await page.getByLabel('Εμφανιζόμενο όνομα').fill('ελένη');
    await page.getByPlaceholder(/Εξάρχεια/).fill('Εξάρχεια');
    await resolveLocation(page, {
      resolve: 'Εντοπισμός περιοχής',
      suggestions: 'Προτάσεις τοποθεσίας',
      warning: 'Δεν ήταν δυνατός ο εντοπισμός',
    });
    await page.getByRole('button', { name: 'Μπείτε στην πλατεία' }).click();
    await page.waitForURL('**/deck', { timeout: 15_000 });
    await expect(page.locator('html')).toHaveAttribute('lang', 'el');

    const profile = await profileFor(email);
    expect(profile.locale).toBe('el');
  });
});

test.describe('English browser defaults', () => {
  test.use({ locale: 'en-US' });

  test('unsupported browser locale falls back to English', async ({ page }) => {
    await page.addInitScript(() => {
      Object.defineProperty(navigator, 'languages', { configurable: true, value: ['fr-FR'] });
      Object.defineProperty(navigator, 'language', { configurable: true, value: 'fr-FR' });
    });
    await page.goto('/login');
    await expect(page.locator('html')).toHaveAttribute('lang', 'en');
    await expect(page.getByRole('button', { name: 'Email me a code' })).toBeVisible();
  });

  test('Settings switches language immediately, persists, reloads, and leaves content languages alone', async ({
    page,
  }) => {
    const email = await createConfirmedUser('i18n-settings');
    await signIn(page, email);
    await completeOnboarding(page, 'switch-user', 'Exarchia');
    const before = await profileFor(email);

    await page.getByRole('link', { name: 'Settings' }).click();
    await page.getByLabel('Display name').fill('unsaved-draft');
    await page.getByRole('button', { name: 'Ελληνικά' }).click();

    await expect(page.locator('html')).toHaveAttribute('lang', 'el');
    await expect(page.getByRole('heading', { name: 'Ρυθμίσεις' })).toBeVisible();
    await expect(page.getByLabel('Εμφανιζόμενο όνομα')).toHaveValue('unsaved-draft');
    await expect(page.getByRole('link', { name: 'Πλατεία' })).toBeVisible();
    await expect
      .poll(async () => (await profileFor(email)).locale)
      .toBe('el');
    expect(await page.evaluate(() => localStorage.getItem('plateia.uiLocale'))).toBe('el');
    expect((await profileFor(email)).languages).toEqual(before.languages);

    await page.reload();
    await expect(page.locator('html')).toHaveAttribute('lang', 'el');
    await expect(page.getByRole('heading', { name: 'Ρυθμίσεις' })).toBeVisible();

    await page.getByRole('button', { name: 'English' }).click();
    await expect(page.locator('html')).toHaveAttribute('lang', 'en');
    await expect.poll(async () => (await profileFor(email)).locale).toBe('en');
    expect((await profileFor(email)).languages).toEqual(before.languages);
  });

  test('RPC failure keeps the selected UI locale, shows a retryable error, and retry persists', async ({
    page,
  }) => {
    const email = await createConfirmedUser('i18n-retry');
    await signIn(page, email);
    await completeOnboarding(page, 'retry-user', 'Exarchia');
    await page.getByRole('link', { name: 'Settings' }).click();

    let failOnce = true;
    await page.route('**/rest/v1/rpc/set_my_locale', async (route) => {
      if (failOnce) {
        failOnce = false;
        await route.fulfill({
          status: 500,
          contentType: 'application/json',
          body: JSON.stringify({ message: 'temporary failure' }),
        });
        return;
      }
      await route.continue();
    });

    await page.getByRole('button', { name: 'Ελληνικά' }).click();
    await expect(page.locator('html')).toHaveAttribute('lang', 'el');
    await expect(page.getByText(/Δεν ήταν δυνατή η αποθήκευση της γλώσσας/)).toBeVisible();
    expect((await profileFor(email)).locale).not.toBe('el');

    await page.getByRole('button', { name: 'Δοκιμή ξανά' }).click();
    await expect.poll(async () => (await profileFor(email)).locale).toBe('el');
    await expect(page.getByText(/Δεν ήταν δυνατή η αποθήκευση της γλώσσας/)).toHaveCount(0);
  });
});
