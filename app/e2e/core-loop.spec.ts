import { expect, test } from '@playwright/test';
import { assertLocalSupabase, completeOnboarding, createConfirmedUser, signIn } from './helpers/auth';

test.beforeAll(() => assertLocalSupabase());

test('core loop: post → swipe → shortlist → chat', async ({ browser }) => {
  const authorEmail = await createConfirmedUser('author');
  const viewerEmail = await createConfirmedUser('viewer');

  const authorCtx = await browser.newContext();
  const author = await authorCtx.newPage();
  await signIn(author, authorEmail);
  await completeOnboarding(author, 'martha', 'Exarchia');

  // Author posts a local note.
  await author.getByRole('button', { name: 'New post', exact: true }).click();
  const note = 'Fresh pastitsio to share — doorbell Papageorgiou.';
  await author.getByPlaceholder('What do you need, or what can you offer?').fill(note);
  await author.getByRole('button', { name: '1d', exact: true }).click();
  await author.getByRole('button', { name: 'Publish note' }).click();
  await expect(author).toHaveURL(/posts\/mine/);
  await expect(author.getByText(note)).toBeVisible();

  const viewerCtx = await browser.newContext();
  const viewer = await viewerCtx.newPage();
  await signIn(viewer, viewerEmail);
  await completeOnboarding(viewer, 'lena', 'Exarchia');

  // Viewer sees it in the deck and shortlists it.
  await viewer.getByRole('button', { name: 'All' }).click();
  await expect(viewer.getByText(note)).toBeVisible();
  await viewer.getByRole('button', { name: 'Interested' }).click();

  // Badge reflects the shortlist.
  const interestedNav = viewer.getByRole('link', { name: /Interested/ });
  await expect(interestedNav).toContainText('1');

  // Start a chat and send a message.
  await interestedNav.click();
  await viewer.getByRole('button', { name: 'Start chat' }).click();
  await expect(viewer).toHaveURL(/chats\//);
  await expect(interestedNav).not.toContainText('1');
  const message = 'Γεια! Τι ώρα σε βολεύει;';
  await viewer.getByPlaceholder('Write a message…').fill(message);
  await viewer.getByRole('button', { name: 'Send' }).click();
  await expect(viewer.getByText(message)).toBeVisible();

  // Back on the shortlist, the button now offers the existing thread.
  await interestedNav.click();
  await expect(viewer.getByRole('button', { name: 'Go to chat' })).toBeVisible();

  // Author sees the thread and the message.
  await author.getByRole('link', { name: 'Chats' }).click();
  await author.getByText('@lena').click();
  await expect(author.getByText(message)).toBeVisible({ timeout: 15_000 });
});
