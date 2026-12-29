import { expect, test } from '@playwright/test';
import { assertLocalSupabase, completeOnboarding, createConfirmedUser, signIn } from './helpers/auth';

test.beforeAll(() => assertLocalSupabase());

test('a long unbroken post does not force a horizontal scrollbar', async ({ browser }) => {
  const authorEmail = await createConfirmedUser('author-long');
  const viewerEmail = await createConfirmedUser('viewer-long');

  const authorCtx = await browser.newContext();
  const author = await authorCtx.newPage();
  await signIn(author, authorEmail);
  await completeOnboarding(author, 'nina', 'Exarchia');

  // One long token, no spaces — the case that used to overflow the row. The
  // suffix keeps the text unique so repeated runs don't collide.
  await author.getByRole('button', { name: 'New post', exact: true }).click();
  const long = `https://example.com/${'a'.repeat(200)}-${Date.now()}`;
  await author.getByPlaceholder('What do you need, or what can you offer?').fill(long);
  await author.getByRole('button', { name: '1d', exact: true }).click();
  await author.getByRole('button', { name: 'Publish note' }).click();
  await expect(author).toHaveURL(/posts\/mine/);

  const viewerCtx = await browser.newContext();
  const viewer = await viewerCtx.newPage();
  await signIn(viewer, viewerEmail);
  await completeOnboarding(viewer, 'lena', 'Exarchia');

  await viewer.getByRole('button', { name: 'All' }).click();
  await expect(viewer.getByText(long)).toBeVisible();

  await viewer.getByRole('button', { name: 'List' }).click();
  await expect(viewer.getByText(long)).toBeVisible();

  // The paragraph itself must wrap, and nothing wider than the shell may exist.
  const paraOverflow = await viewer.evaluate((text) => {
    const el = Array.from(document.querySelectorAll('p')).find((p) => p.textContent === text);
    return el ? el.scrollWidth - el.clientWidth : Number.NaN;
  }, long);
  expect(paraOverflow).toBe(0);

  const mainOverflow = await viewer.evaluate(() => {
    const main = document.querySelector('main');
    return main ? main.scrollWidth - main.clientWidth : Number.NaN;
  });
  expect(mainOverflow).toBe(0);
});
