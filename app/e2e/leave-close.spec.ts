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

test('group originator close/reopen and member leave/rejoin', async ({ browser }) => {
  const authorEmail = await createConfirmedUser('leave-group-author');
  const viewerEmail = await createConfirmedUser('leave-group-viewer');

  const authorCtx = await browser.newContext();
  const author = await authorCtx.newPage();
  await signIn(author, authorEmail);
  await completeOnboarding(author, 'anna', 'Exarchia');

  const note = `Leave close group note ${Date.now()}: moving boxes.`;
  await publishPost(author, note);

  const viewerCtx = await browser.newContext();
  const viewer = await viewerCtx.newPage();
  await signIn(viewer, viewerEmail);
  await completeOnboarding(viewer, 'bob', 'Exarchia');
  await startChatOnNote(viewer, note, 'I can help.');

  // Author adds Bob to the post group.
  await author.getByRole('link', { name: 'Chats' }).click();
  await author.getByText('I can help.').click();
  await author.getByRole('button', { name: 'Add to group chat' }).click();
  await expect(author).toHaveURL(/chats\//);
  await expect(author.getByText('Group chat')).toBeVisible();
  await expect(author.getByRole('button', { name: 'Manage people' })).toBeVisible();
  await expect(author.getByRole('button', { name: 'Close chat' })).toBeVisible();

  // Viewer opens the group.
  await viewer.reload();
  await viewer.getByRole('link', { name: 'Chats' }).click();
  const viewerGroupRow = viewer.getByRole('button', { name: /Group chat/ });
  await expect(viewerGroupRow).toBeVisible({ timeout: 15_000 });
  await viewerGroupRow.click();
  await expect(viewer).toHaveURL(/chats\//);

  // Originator closes group.
  await author.getByRole('button', { name: 'Close chat' }).click();
  const closeDialog = author.getByRole('dialog');
  await expect(closeDialog).toContainText('Close this group chat?');
  await closeDialog.getByRole('button', { name: 'Close chat' }).click();
  await expect(author.getByPlaceholder('Chat closed')).toBeDisabled();
  await expect(author.getByRole('button', { name: 'Reopen chat' })).toBeVisible();

  // Member sees closed state and can still leave.
  await viewer.reload();
  await expect(viewer.getByPlaceholder('Chat closed')).toBeDisabled();
  await expect(viewer.getByRole('button', { name: 'Reopen chat' })).toHaveCount(0);
  await viewer.getByRole('button', { name: 'Leave group' }).click();
  const leaveDialog = viewer.getByRole('dialog');
  await expect(leaveDialog).toContainText('Leave this group?');
  await leaveDialog.getByRole('button', { name: 'Leave group' }).click();
  await expect(viewer.getByText('You left this group. History is read-only until you rejoin.')).toBeVisible();
  await expect(viewer.getByRole('button', { name: 'Rejoin' })).toBeVisible();

  // Originator reopens, then sends a message hidden from the leaver.
  await author.getByRole('button', { name: 'Reopen chat' }).click();
  await expect(author.getByPlaceholder('Write a message…')).toBeEnabled();
  await author.getByPlaceholder('Write a message…').fill('after leave');
  await author.getByRole('button', { name: 'Send' }).click();
  await expect(author.getByText('after leave')).toBeVisible();

  await viewer.reload();
  await expect(viewer.getByText('You left this group. History is read-only until you rejoin.')).toBeVisible();
  await expect(viewer.getByText('after leave')).toHaveCount(0);

  await viewer.getByRole('button', { name: 'Rejoin' }).click();
  await expect(viewer.getByText('after leave')).toBeVisible({ timeout: 15_000 });
  await expect(viewer.getByPlaceholder('Write a message…')).toBeEnabled();
});

test('direct chat close flags require both members to reopen', async ({ browser }) => {
  const authorEmail = await createConfirmedUser('leave-direct-author');
  const viewerEmail = await createConfirmedUser('leave-direct-viewer');

  const authorCtx = await browser.newContext();
  const author = await authorCtx.newPage();
  await signIn(author, authorEmail);
  await completeOnboarding(author, 'anna', 'Exarchia');

  const note = `Leave close direct note ${Date.now()}: spare ladder.`;
  await publishPost(author, note);

  const viewerCtx = await browser.newContext();
  const viewer = await viewerCtx.newPage();
  await signIn(viewer, viewerEmail);
  await completeOnboarding(viewer, 'bob', 'Exarchia');
  await startChatOnNote(viewer, note, 'Ladder message.');

  await author.getByRole('link', { name: 'Chats' }).click();
  await author.getByText('Ladder message.').click();
  await expect(author).toHaveURL(/chats\//);

  // Author closes direct chat.
  await author.getByRole('button', { name: 'Close chat' }).click();
  const closeDialog = author.getByRole('dialog');
  await expect(closeDialog).toContainText('Close this chat?');
  await closeDialog.getByRole('button', { name: 'Close chat' }).click();
  await expect(author.getByPlaceholder('You closed this chat')).toBeDisabled();
  await expect(author.getByRole('button', { name: 'Reopen chat' })).toBeVisible();

  // Viewer sees closed and can also close their own flag.
  await viewer.reload();
  await expect(viewer.getByPlaceholder('Chat closed')).toBeDisabled();
  await expect(viewer.getByRole('button', { name: 'Close chat' })).toBeVisible();
  await viewer.getByRole('button', { name: 'Close chat' }).click();
  const viewerCloseDialog = viewer.getByRole('dialog');
  await viewerCloseDialog.getByRole('button', { name: 'Close chat' }).click();
  await expect(viewer.getByPlaceholder('Both people must reopen this chat')).toBeDisabled();

  // Both closed: author reopening alone is not enough.
  await author.reload();
  await expect(author.getByPlaceholder('Both people must reopen this chat')).toBeDisabled();
  await author.getByRole('button', { name: 'Reopen chat' }).click();
  await expect(author.getByPlaceholder('Chat closed')).toBeDisabled();
  await expect(author.getByRole('button', { name: 'Close chat' })).toBeVisible();

  await viewer.reload();
  await expect(viewer.getByPlaceholder('You closed this chat')).toBeDisabled();
  await viewer.getByRole('button', { name: 'Reopen chat' }).click();
  await expect(viewer.getByPlaceholder('Write a message…')).toBeEnabled();

  await author.reload();
  await expect(author.getByPlaceholder('Write a message…')).toBeEnabled();
  await author.getByPlaceholder('Write a message…').fill('Open again.');
  await author.getByRole('button', { name: 'Send' }).click();
  await expect(author.getByText('Open again.')).toBeVisible();
});
