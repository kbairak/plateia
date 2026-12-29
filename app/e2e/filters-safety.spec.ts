import { expect, test } from '@playwright/test';
import { assertLocalSupabase, completeOnboarding, createConfirmedUser, signIn } from './helpers/auth';

test.beforeAll(() => assertLocalSupabase());

test('signed-out users cannot reach the app', async ({ page }) => {
  await page.goto('/deck');
  await expect(page).toHaveURL(/\/login/);
});

test('language filter hides then reveals a foreign-language remote post', async ({ browser }) => {
  const authorEmail = await createConfirmedUser('author-lang');
  const viewerEmail = await createConfirmedUser('viewer-lang');

  const authorCtx = await browser.newContext();
  const author = await authorCtx.newPage();
  await signIn(author, authorEmail);
  await completeOnboarding(author, 'greta', 'Exarchia');

  const german = 'Kann jemand am Samstag beim Umzug helfen?';
  await author.getByRole('button', { name: 'New post', exact: true }).click();
  await author.getByPlaceholder('What do you need, or what can you offer?').fill(german);
  await author.getByRole('button', { name: 'Remote / anywhere' }).click();
  await author.locator('select').selectOption('de');
  await author.getByRole('button', { name: '1d', exact: true }).click();
  await author.getByRole('button', { name: 'Publish note' }).click();
  await expect(author).toHaveURL(/posts\/mine/);

  const viewerCtx = await browser.newContext();
  const viewer = await viewerCtx.newPage();
  await signIn(viewer, viewerEmail);
  await completeOnboarding(viewer, 'lena', 'Exarchia');

  await viewer.getByRole('button', { name: 'Remote' }).click();
  await expect(viewer.getByText(german)).toHaveCount(0);

  // Add German to the language filter.
  await viewer.getByLabel('Languages').click();
  await viewer.locator('label', { hasText: 'Deutsch' }).getByRole('checkbox').check();
  await viewer.keyboard.press('Escape');
  await expect(viewer.getByText(german)).toBeVisible({ timeout: 15_000 });
});

test('NSFW posts stay hidden until the viewer opts in', async ({ browser }) => {
  const authorEmail = await createConfirmedUser('author-nsfw');
  const viewerEmail = await createConfirmedUser('viewer-nsfw');

  const authorCtx = await browser.newContext();
  const author = await authorCtx.newPage();
  await signIn(author, authorEmail);
  await completeOnboarding(author, 'vicky', 'Exarchia');

  const nsfwNote = 'Experienced couple open to respectful proposals.';
  await author.getByRole('button', { name: 'New post', exact: true }).click();
  await author.getByPlaceholder('What do you need, or what can you offer?').fill(nsfwNote);
  await author.getByRole('button', { name: 'Mark as NSFW' }).click();
  await author.getByRole('button', { name: '1d', exact: true }).click();
  await author.getByRole('button', { name: 'Publish note' }).click();
  await expect(author).toHaveURL(/posts\/mine/);

  const viewerCtx = await browser.newContext();
  const viewer = await viewerCtx.newPage();
  await signIn(viewer, viewerEmail);
  await completeOnboarding(viewer, 'lena', 'Exarchia');

  await viewer.getByRole('button', { name: 'All' }).click();
  await expect(viewer.getByText(nsfwNote)).toHaveCount(0);

  await viewer.getByRole('button', { name: 'Show NSFW' }).click();
  await expect(viewer.getByText(nsfwNote)).toBeVisible({ timeout: 15_000 });
});
