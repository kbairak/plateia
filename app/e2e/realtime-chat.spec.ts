import { expect, test } from '@playwright/test';
import { assertLocalSupabase, completeOnboarding, createConfirmedUser, signIn } from './helpers/auth';

test.beforeAll(() => assertLocalSupabase());

test('a new chat appears in the author list the moment the first message is sent', async ({
  browser,
}) => {
  const authorEmail = await createConfirmedUser('author-live');
  const viewerEmail = await createConfirmedUser('viewer-live');

  const authorCtx = await browser.newContext();
  const author = await authorCtx.newPage();
  await signIn(author, authorEmail);
  await completeOnboarding(author, 'nina', 'Exarchia');

  await author.getByRole('button', { name: 'New post', exact: true }).click();
  const note = 'Live-preview note: spare sourdough starter going.';
  await author.getByPlaceholder('What do you need, or what can you offer?').fill(note);
  await author.getByRole('button', { name: '1d', exact: true }).click();
  await author.getByRole('button', { name: 'Publish note' }).click();
  await expect(author).toHaveURL(/posts\/mine/);

  // The author parks on Chats with an empty list and never navigates again.
  await author.getByRole('link', { name: 'Chats' }).click();
  await expect(author.getByText('No conversations yet.')).toBeVisible();

  const viewerCtx = await browser.newContext();
  const viewer = await viewerCtx.newPage();
  await signIn(viewer, viewerEmail);
  await completeOnboarding(viewer, 'lena', 'Exarchia');

  await viewer.getByRole('button', { name: 'All' }).click();
  await expect(viewer.getByText(note)).toBeVisible();
  await viewer.getByRole('button', { name: 'Interested' }).click();

  const interestedNav = viewer.getByRole('link', { name: /Interested/ });
  await expect(interestedNav).toContainText('1');
  await interestedNav.click();

  // Opening the chat alone must not reach the author...
  await viewer.getByRole('button', { name: 'Start chat' }).click();
  await expect(viewer).toHaveURL(/chats\//);
  await expect(author.getByText('No conversations yet.')).toBeVisible();

  // ...only the first message does, and it must land without a reload.
  const message = 'Γεια! Ξεκινάμε;';
  await viewer.getByPlaceholder('Write a message…').fill(message);
  await viewer.getByRole('button', { name: 'Send' }).click();
  await expect(viewer.getByText(message)).toBeVisible();

  await expect(author.getByText(message)).toBeVisible({ timeout: 15_000 });
  await expect(author.getByText('No conversations yet.')).toHaveCount(0);

  // It is flagged unread, and the nav badge counts it.
  await expect(author.locator('[aria-label="Unread"]')).toBeVisible();
  const chatsNav = author.getByRole('link', { name: 'Chats' });
  await expect(chatsNav).toContainText('1');

  // A second message updates that same row *in place* — no reload, no reset of
  // what the author has already loaded.
  const second = 'Δεύτερο μήνυμα — τα λέμε!';
  await viewer.getByPlaceholder('Write a message…').fill(second);
  await viewer.getByRole('button', { name: 'Send' }).click();
  await expect(viewer.getByText(second)).toBeVisible();

  await expect(author.getByText(second)).toBeVisible({ timeout: 15_000 });
  await expect(author.getByText(message)).toHaveCount(0); // the preview was replaced

  // Opening the thread clears the unread flag and the badge.
  await author.getByText(second).click();
  await expect(author).toHaveURL(/chats\//);
  await expect(author.locator('[aria-label="Unread"]')).toHaveCount(0);
  await expect(chatsNav).not.toContainText('1');
});
