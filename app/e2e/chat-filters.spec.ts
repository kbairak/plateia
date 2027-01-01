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

async function startChatOnNote(
  page: import('@playwright/test').Page,
  note: string,
  message: string,
) {
  await page.getByRole('link', { name: 'Deck' }).click();
  await page.getByRole('button', { name: 'All' }).click();
  await page.getByRole('button', { name: 'List' }).click();
  const deckRow = page.locator('li', { hasText: note });
  await expect(deckRow).toBeVisible();
  await deckRow.getByRole('button', { name: 'Interested' }).click();
  await page.getByRole('link', { name: /Interested/ }).click();
  const row = page.locator('li', { hasText: note });
  await row.getByRole('button', { name: 'Start chat' }).click();
  await expect(page).toHaveURL(/chats\//);
  await page.getByPlaceholder('Write a message…').fill(message);
  await page.getByRole('button', { name: 'Send' }).click();
  await expect(page.getByText(message)).toBeVisible();
}

test('post and user chat filters are URL-driven and clearable', async ({ browser }) => {
  const authorEmail = await createConfirmedUser('filter-author');
  const viewerEmail = await createConfirmedUser('filter-viewer');

  const authorCtx = await browser.newContext();
  const author = await authorCtx.newPage();
  await signIn(author, authorEmail);
  await completeOnboarding(author, 'anna', 'Exarchia');

  const stamp = Date.now();
  const firstNote = `Filter test one ${stamp}: lend a ladder this weekend.`;
  const secondNote = `Filter test two ${stamp}: spare plant pots going.`;
  await publishPost(author, firstNote);
  await publishPost(author, secondNote);

  const viewerCtx = await browser.newContext();
  const viewer = await viewerCtx.newPage();
  await signIn(viewer, viewerEmail);
  await completeOnboarding(viewer, 'bob', 'Exarchia');

  await startChatOnNote(viewer, firstNote, 'Ladder message.');
  await startChatOnNote(viewer, secondNote, 'Pots message.');

  // Author's post card opens Chats filtered to that post.
  await author.reload();
  const firstCard = author.locator('li', { hasText: firstNote });
  await firstCard.getByRole('button', { name: 'Open chats' }).click();
  await expect(author).toHaveURL(/\/chats\?post=/);
  await expect(author.getByText('Showing chats for one post')).toBeVisible();
  await expect(author.getByText('Ladder message.')).toBeVisible();
  await expect(author.getByText('Pots message.')).toHaveCount(0);

  await author.getByRole('button', { name: 'Clear filter' }).click();
  await expect(author).toHaveURL(/\/chats$/);
  await expect(author.getByText('Showing chats for one post')).toHaveCount(0);
  await expect(author.getByText('Pots message.')).toBeVisible();

  // Any handle link opens Chats filtered to that person.
  await author.getByRole('link', { name: '@bob' }).first().click();
  await expect(author).toHaveURL(/\/chats\?user=/);
  await expect(author.getByText('Showing chats with @bob')).toBeVisible();
  await expect(author.getByText('Ladder message.')).toBeVisible();
  await expect(author.getByText('Pots message.')).toBeVisible();

  await author.getByRole('button', { name: 'Clear filter' }).click();
  await expect(author).toHaveURL(/\/chats$/);

  // The thread header handle links to the same person filter.
  await author.getByText('Pots message.').click();
  await expect(author).toHaveURL(/\/chats\//);
  await author.getByRole('link', { name: '@bob' }).click();
  await expect(author).toHaveURL(/\/chats\?user=/);
  await expect(author.getByText('Showing chats with @bob')).toBeVisible();
});
