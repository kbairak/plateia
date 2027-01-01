import { expect, test } from '@playwright/test';
import { assertLocalSupabase, completeOnboarding, createConfirmedUser, signIn } from './helpers/auth';

test.beforeAll(() => assertLocalSupabase());

async function publishPost(page: import('@playwright/test').Page, note: string) {
  await page.getByRole('button', { name: 'New post', exact: true }).click();
  await page.getByPlaceholder('What do you need, or what can you offer?').fill(note);
  await page.getByRole('button', { name: '1d', exact: true }).click();
  await page.getByRole('button', { name: 'Publish note' }).click();
  await expect(page).toHaveURL(/posts\/mine/);
}

test('reports posts from Deck and Interested while keeping content', async ({ browser }) => {
  const authorEmail = await createConfirmedUser('report-post-author');
  const viewerEmail = await createConfirmedUser('report-post-viewer');

  const authorCtx = await browser.newContext();
  const author = await authorCtx.newPage();
  await signIn(author, authorEmail);
  await completeOnboarding(author, 'anna', 'Exarchia');

  const note = `Report post note ${Date.now()}: spare boxes.`;
  await publishPost(author, note);

  const viewerCtx = await browser.newContext();
  const viewer = await viewerCtx.newPage();
  await signIn(viewer, viewerEmail);
  await completeOnboarding(viewer, 'bob', 'Exarchia');

  await viewer.getByRole('button', { name: 'All' }).click();
  await viewer.getByRole('button', { name: 'List' }).click();
  const deckRow = viewer.locator('li', { hasText: note });
  await expect(deckRow).toBeVisible({ timeout: 15_000 });
  await deckRow.getByRole('button', { name: 'Report' }).click();

  let dialog = viewer.getByRole('dialog');
  await expect(dialog).toContainText('Report post');
  await expect(dialog.getByRole('button', { name: 'Unmarked NSFW' })).toBeVisible();
  await expect(dialog.getByRole('button', { name: 'Submit report' })).toBeDisabled();
  await dialog.getByRole('button', { name: 'Spam' }).click();
  await dialog.getByLabel('Details (optional)').fill('Duplicate advert');
  await dialog.getByRole('button', { name: 'Submit report' }).click();
  await expect(viewer.getByText('Report sent. Thanks.')).toBeVisible();
  await expect(viewer.getByText(note)).toBeVisible();

  // Move the still-visible post to Interested and report it from there too.
  await deckRow.getByRole('button', { name: 'Interested' }).click();
  await viewer.getByRole('link', { name: /Interested/ }).click();
  const interestedRow = viewer.locator('li', { hasText: note });
  await expect(interestedRow).toBeVisible({ timeout: 15_000 });
  await interestedRow.getByRole('button', { name: 'Report' }).click();
  dialog = viewer.getByRole('dialog');
  await dialog.getByRole('button', { name: 'Other' }).click();
  await dialog.getByRole('button', { name: 'Submit report' }).click();
  await expect(viewer.getByText('Report sent. Thanks.')).toBeVisible();
  await expect(viewer.getByText(note)).toBeVisible();
});

test('reports non-own chat messages but not own messages', async ({ browser }) => {
  const authorEmail = await createConfirmedUser('report-msg-author');
  const viewerEmail = await createConfirmedUser('report-msg-viewer');

  const authorCtx = await browser.newContext();
  const author = await authorCtx.newPage();
  await signIn(author, authorEmail);
  await completeOnboarding(author, 'anna', 'Exarchia');

  const note = `Report message note ${Date.now()}: spare ladder.`;
  await publishPost(author, note);

  const viewerCtx = await browser.newContext();
  const viewer = await viewerCtx.newPage();
  await signIn(viewer, viewerEmail);
  await completeOnboarding(viewer, 'bob', 'Exarchia');

  await viewer.getByRole('button', { name: 'All' }).click();
  await expect(viewer.getByText(note)).toBeVisible({ timeout: 15_000 });
  await viewer.getByRole('button', { name: 'List' }).click();
  const deckRow = viewer.locator('li', { hasText: note });
  await deckRow.getByRole('button', { name: 'Interested' }).click();
  await viewer.getByRole('link', { name: /Interested/ }).click();
  await viewer.locator('li', { hasText: note }).getByRole('button', { name: 'Start chat' }).click();
  await expect(viewer).toHaveURL(/chats\//);
  await viewer.getByPlaceholder('Write a message…').fill('Viewer own message.');
  await viewer.getByRole('button', { name: 'Send' }).click();
  await expect(viewer.getByText('Viewer own message.')).toBeVisible();

  await author.getByRole('link', { name: 'Chats' }).click();
  await author.getByText('Viewer own message.').click();
  await expect(author).toHaveURL(/chats\//);
  await author.getByPlaceholder('Write a message…').fill('Author reportable message.');
  await author.getByRole('button', { name: 'Send' }).click();
  await expect(author.getByText('Author reportable message.')).toBeVisible();

  await viewer.reload();
  await expect(viewer.getByText('Author reportable message.')).toBeVisible({ timeout: 15_000 });

  const ownBubble = viewer.getByText('Viewer own message.');
  await expect(ownBubble.locator('..').getByRole('button', { name: 'Report' })).toHaveCount(0);

  const otherBubble = viewer.getByText('Author reportable message.');
  await otherBubble.locator('..').getByRole('button', { name: 'Report' }).click();
  const dialog = viewer.getByRole('dialog');
  await expect(dialog).toContainText('Report message');
  await expect(dialog.getByRole('button', { name: 'Sexual content' })).toBeVisible();
  await dialog.getByRole('button', { name: 'Harassment or abuse' }).click();
  await dialog.getByLabel('Details (optional)').fill('Mean reply');
  await dialog.getByRole('button', { name: 'Submit report' }).click();
  await expect(viewer.getByText('Report sent. Thanks.')).toBeVisible();
  await expect(viewer.getByText('Author reportable message.')).toBeVisible();
});
