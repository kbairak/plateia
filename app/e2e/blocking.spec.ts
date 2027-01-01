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
  await page.getByRole('button', { name: 'All' }).click();
  await expect(page.getByText(note)).toBeVisible({ timeout: 15_000 });
  await page.getByRole('button', { name: 'List' }).click();
  const deckRow = page.locator('li', { hasText: note });
  await deckRow.getByRole('button', { name: 'Interested' }).click();
  await page.getByRole('link', { name: /Interested/ }).click();
  const row = page.locator('li', { hasText: note });
  await row.getByRole('button', { name: 'Start chat' }).click();
  await expect(page).toHaveURL(/chats\//);
  await page.getByPlaceholder('Write a message…').fill(message);
  await page.getByRole('button', { name: 'Send' }).click();
  await expect(page.getByText(message)).toBeVisible();
}

test('direct chat block shows blocked states and can be undone from Settings', async ({ browser }) => {
  const authorEmail = await createConfirmedUser('block-direct-author');
  const viewerEmail = await createConfirmedUser('block-direct-viewer');

  const authorCtx = await browser.newContext();
  const author = await authorCtx.newPage();
  await signIn(author, authorEmail);
  await completeOnboarding(author, 'anna', 'Exarchia');

  const note = `Block direct note ${Date.now()}: spare ladder available.`;
  await publishPost(author, note);

  const viewerCtx = await browser.newContext();
  const viewer = await viewerCtx.newPage();
  await signIn(viewer, viewerEmail);
  await completeOnboarding(viewer, 'bob', 'Exarchia');

  // Viewer sees the post and opens a direct chat.
  await startChatOnNote(viewer, note, 'Hello about the ladder.');

  await author.getByRole('link', { name: 'Chats' }).click();
  await author.getByText('Hello about the ladder.').click();
  await expect(author).toHaveURL(/chats\//);
  await author.getByPlaceholder('Write a message…').fill('Thanks, still available.');
  await author.getByRole('button', { name: 'Send' }).click();
  await expect(author.getByText('Thanks, still available.')).toBeVisible();
  await author.getByRole('button', { name: 'Block @bob' }).click();
  const blockDialog = author.getByRole('dialog');
  await expect(blockDialog).toContainText('Block @bob?');
  await blockDialog.getByRole('button', { name: 'Block @bob' }).click();

  await expect(author.getByText('@bob (blocked)')).toBeVisible();
  await expect(author.getByPlaceholder('You can no longer message this person.')).toBeDisabled();

  // Target sees history and disabled composer with incoming placeholder.
  await viewer.reload();
  await expect(viewer.getByText('Hello about the ladder.')).toBeVisible();
  await expect(viewer.getByPlaceholder('@anna has blocked you')).toBeVisible();
  await expect(viewer.getByPlaceholder('@anna has blocked you')).toBeDisabled();

  // Mutual post hiding: viewer no longer sees author's post in the deck.
  await viewer.getByRole('link', { name: 'Deck' }).click();
  await viewer.getByRole('button', { name: 'All' }).click();
  await expect(viewer.getByText(note)).toHaveCount(0);

  // Author sees blocked user in Chats and can unblock from Settings.
  await author.getByRole('link', { name: 'Chats' }).click();
  await expect(author.getByRole('link', { name: '@bob (blocked)' })).toBeVisible();

  await author.getByRole('link', { name: 'Settings' }).click();
  await author.getByRole('button', { name: 'Blocked users' }).click();
  await expect(author).toHaveURL(/settings\/blocked/);
  await expect(author.getByText('@bob')).toBeVisible();
  await author.getByRole('button', { name: 'Unblock' }).click();
  const unblockDialog = author.getByRole('dialog');
  await expect(unblockDialog).toContainText('Unblock @bob?');
  await unblockDialog.getByRole('button', { name: 'Unblock' }).click();
  await expect(author.getByText("You haven't blocked anyone.")).toBeVisible();

  // Unblocking restores the target's composer.
  await viewer.getByRole('link', { name: 'Chats' }).click();
  await viewer.getByText('Thanks, still available.').click();
  await expect(viewer).toHaveURL(/chats\//);
  await expect(viewer.getByPlaceholder('Write a message…')).toBeEnabled();
});

test('handle-filtered Chats CTA blocks and unblocks with confirmation', async ({ browser }) => {
  const authorEmail = await createConfirmedUser('block-filter-author');
  const viewerEmail = await createConfirmedUser('block-filter-viewer');

  const authorCtx = await browser.newContext();
  const author = await authorCtx.newPage();
  await signIn(author, authorEmail);
  await completeOnboarding(author, 'anna', 'Exarchia');

  const note = `Block filter note ${Date.now()}: spare plant pots.`;
  await publishPost(author, note);

  const viewerCtx = await browser.newContext();
  const viewer = await viewerCtx.newPage();
  await signIn(viewer, viewerEmail);
  await completeOnboarding(viewer, 'bob', 'Exarchia');
  await expect(viewer.getByText(note)).toBeVisible({ timeout: 15_000 });
  await startChatOnNote(viewer, note, 'Pots message.');

  await author.getByRole('link', { name: 'Chats' }).click();
  const handleLink = author.getByRole('link', { name: '@bob' }).first();
  await expect(handleLink).toBeVisible({ timeout: 15_000 });
  await handleLink.click();
  await expect(author).toHaveURL(/\/chats\?user=/);
  await expect(author.getByText('Showing chats with @bob')).toBeVisible();

  // Block from the CTA next to Clear filter.
  await author.getByRole('button', { name: 'Block', exact: true }).click();
  const blockDialog = author.getByRole('dialog');
  await expect(blockDialog).toContainText('Block @bob?');
  await blockDialog.getByRole('button', { name: 'Block', exact: true }).click();
  await expect(author.getByRole('button', { name: 'Unblock', exact: true })).toBeVisible();

  // Viewer loses the author's post from the deck.
  await viewer.reload();
  await expect(viewer.getByText(note)).toHaveCount(0);

  // Unblock from the CTA restores visibility.
  await author.getByRole('button', { name: 'Unblock', exact: true }).click();
  const unblockDialog = author.getByRole('dialog');
  await expect(unblockDialog).toContainText('Unblock @bob?');
  await unblockDialog.getByRole('button', { name: 'Unblock', exact: true }).click();
  await expect(author.getByRole('button', { name: 'Block', exact: true })).toBeVisible();

  await viewer.reload();
  await expect(viewer.getByText(note)).toBeVisible({ timeout: 15_000 });
});

test('group originator block freezes target history and labels member blocks', async ({ browser }) => {
  const authorEmail = await createConfirmedUser('block-group-author');
  const viewerEmail = await createConfirmedUser('block-group-viewer');
  const thirdEmail = await createConfirmedUser('block-group-third');

  const authorCtx = await browser.newContext();
  const author = await authorCtx.newPage();
  await signIn(author, authorEmail);
  await completeOnboarding(author, 'anna', 'Exarchia');

  const note = `Block group note ${Date.now()}: help moving boxes.`;
  await publishPost(author, note);

  const viewerCtx = await browser.newContext();
  const viewer = await viewerCtx.newPage();
  await signIn(viewer, viewerEmail);
  await completeOnboarding(viewer, 'bob', 'Exarchia');
  await startChatOnNote(viewer, note, 'I can bring plates.');

  const thirdCtx = await browser.newContext();
  const third = await thirdCtx.newPage();
  await signIn(third, thirdEmail);
  await completeOnboarding(third, 'cara', 'Exarchia');
  await startChatOnNote(third, note, 'I know the clerk.');

  // Author adds Bob to the post group from their direct chat, then adds Cara
  // through group management.
  await author.getByRole('link', { name: 'Chats' }).click();
  await author.getByText('I can bring plates.').click();
  await expect(author).toHaveURL(/chats\//);
  await author.getByRole('button', { name: 'Add to group chat' }).click();
  await expect(author).toHaveURL(/chats\//);
  await expect(author.getByText('Group chat')).toBeVisible();

  await author.getByRole('button', { name: 'Manage people' }).click();
  let sheet = author.getByRole('dialog');
  await expect(sheet.getByRole('checkbox', { name: '@bob' })).toBeChecked();
  await expect(sheet.getByRole('checkbox', { name: '@cara' })).not.toBeChecked();
  await sheet.getByRole('checkbox', { name: '@cara' }).check();
  await sheet.getByRole('button', { name: 'Save group' }).click();
  await expect(author.getByRole('dialog')).toHaveCount(0);

  await author.getByPlaceholder('Write a message…').fill('group start');
  await author.getByRole('button', { name: 'Send' }).click();
  await expect(author.getByText('group start')).toBeVisible();

  // Owner blocks Bob from group management.
  await author.getByRole('button', { name: 'Manage people' }).click();
  sheet = author.getByRole('dialog');
  const bobRow = sheet.locator('li', { hasText: '@bob' });
  await bobRow.getByRole('button', { name: 'Block' }).click();
  await expect(sheet).toContainText('Block @bob?');
  await sheet.getByRole('button', { name: 'Block', exact: true }).click();
  await expect(author.getByRole('dialog')).toHaveCount(0);
  await expect(author.getByText('@bob (blocked)').first()).toBeVisible();

  await author.getByPlaceholder('Write a message…').fill('owner after block');
  await author.getByRole('button', { name: 'Send' }).click();
  await expect(author.getByText('owner after block')).toBeVisible();

  // Viewer sees frozen history through block time, placeholder, and hidden post.
  await viewer.reload();
  await viewer.getByRole('link', { name: 'Chats' }).click();
  const viewerGroupRow = viewer.getByRole('button', { name: /Group chat/ });
  await expect(viewerGroupRow).toBeVisible({ timeout: 15_000 });
  await viewerGroupRow.click();
  await expect(viewer).toHaveURL(/chats\//);
  await expect(viewer.getByText('group start')).toBeVisible();
  await expect(viewer.getByText('owner after block')).toHaveCount(0);
  await expect(viewer.getByText('Post unavailable')).toBeVisible();
  await expect(viewer.getByPlaceholder('@anna has blocked you')).toBeVisible();
  await expect(viewer.getByPlaceholder('@anna has blocked you')).toBeDisabled();

  // Third party is unrestricted, cannot manage group, and can still send.
  await third.reload();
  await third.getByRole('link', { name: 'Chats' }).click();
  const thirdGroupRow = third.getByRole('button', { name: /Group chat/ });
  await expect(thirdGroupRow).toBeVisible({ timeout: 15_000 });
  await thirdGroupRow.click();
  await expect(third.getByText('owner after block')).toBeVisible();
  await expect(third.getByRole('button', { name: 'Manage people' })).toHaveCount(0);
  await third.getByPlaceholder('Write a message…').fill('third after block');
  await third.getByRole('button', { name: 'Send' }).click();
  await expect(third.getByText('third after block')).toBeVisible();

  // Target still cannot see post-block messages from third party or owner.
  await viewer.reload();
  await expect(viewer.getByText('third after block')).toHaveCount(0);
  await expect(viewer.getByText('owner after block')).toHaveCount(0);

  // Owner continues to see third-party messages and blocked member label.
  await author.reload();
  await expect(author.getByText('third after block')).toBeVisible({ timeout: 15_000 });
  await expect(author.getByText('@bob (blocked)').first()).toBeVisible();
});
