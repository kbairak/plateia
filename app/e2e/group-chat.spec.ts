import { expect, test } from '@playwright/test';
import { assertLocalSupabase, completeOnboarding, createConfirmedUser, signIn } from './helpers/auth';

test.beforeAll(() => assertLocalSupabase());

async function openInterestedChat(
  browser: import('@playwright/test').Browser,
  email: string,
  handle: string,
  note: string,
  message: string,
) {
  const ctx = await browser.newContext();
  const page = await ctx.newPage();
  await signIn(page, email);
  await completeOnboarding(page, handle, 'Exarchia');
  await page.getByRole('button', { name: 'All' }).click();
  await expect(page.getByText(note)).toBeVisible();
  await page.getByRole('button', { name: 'Interested' }).click();
  await page.getByRole('link', { name: /Interested/ }).click();
  await page.getByRole('button', { name: 'Start chat' }).click();
  await expect(page).toHaveURL(/chats\//);
  await page.getByPlaceholder('Write a message…').fill(message);
  await page.getByRole('button', { name: 'Send' }).click();
  await expect(page.getByText(message)).toBeVisible();
  return page;
}

test('post author adds a subset of chatters to the post group chat', async ({ browser }) => {
  const authorEmail = await createConfirmedUser('group-author');
  const bobEmail = await createConfirmedUser('group-bob');
  const caraEmail = await createConfirmedUser('group-cara');

  const authorCtx = await browser.newContext();
  const author = await authorCtx.newPage();
  await signIn(author, authorEmail);
  await completeOnboarding(author, 'anna', 'Exarchia');

  const note = 'Surprise cake for the midnight mini-market clerk on New Year’s Eve.';
  await author.getByRole('button', { name: 'New post', exact: true }).click();
  await author.getByPlaceholder('What do you need, or what can you offer?').fill(note);
  await author.getByRole('button', { name: '1d', exact: true }).click();
  await author.getByRole('button', { name: 'Publish note' }).click();
  await expect(author).toHaveURL(/posts\/mine/);

  const bob = await openInterestedChat(browser, bobEmail, 'bob', note, 'I can bring plates.');
  const cara = await openInterestedChat(browser, caraEmail, 'cara', note, 'I know the clerk.');

  // A non-author never sees the add action in a direct chat.
  await expect(bob.getByRole('button', { name: 'Add to group chat' })).toHaveCount(0);

  // Author adds Bob from the direct chat header and lands in the new group.
  await author.getByRole('link', { name: 'Chats' }).click();
  await author.getByText('I can bring plates.').click();
  await expect(author).toHaveURL(/chats\//);
  await expect(author.getByRole('button', { name: 'Add to group chat' })).toBeVisible();
  await author.getByRole('button', { name: 'Add to group chat' }).click();
  await expect(author).toHaveURL(/chats\//);
  await expect(author.getByText('Group chat')).toBeVisible();
  await expect(author.getByRole('link', { name: '@bob' })).toBeVisible();

  // The group is already listed in Chats before any message is sent.
  await author.getByRole('link', { name: 'Chats' }).click();
  const authorGroupRow = author.getByRole('button', { name: /Group chat/ });
  await expect(authorGroupRow).toBeVisible();
  await expect(authorGroupRow).toContainText('2 people');
  await authorGroupRow.click();

  // Manage people stays a pure picker.
  await author.getByRole('button', { name: 'Manage people' }).click();
  const sheet = author.getByRole('dialog');
  await expect(sheet.getByRole('checkbox', { name: '@bob' })).toBeChecked();
  await expect(sheet.getByRole('checkbox', { name: '@cara' })).not.toBeChecked();
  await expect(sheet.getByRole('button', { name: 'Open group chat' })).toHaveCount(0);
  await sheet.getByRole('button', { name: 'Cancel' }).click();
  await expect(sheet).toHaveCount(0);

  const plan = 'Plan: cake at the market, 9pm.';
  await author.getByPlaceholder('Write a message…').fill(plan);
  await author.getByRole('button', { name: 'Send' }).click();
  await expect(author.getByText(plan)).toBeVisible();

  // Bob sees and can open the group; Cara never sees it.
  await bob.getByRole('link', { name: 'Chats' }).click();
  const groupRow = bob.getByRole('button', { name: /Group chat/ });
  await expect(groupRow).toBeVisible({ timeout: 15_000 });
  await expect(groupRow).toContainText('2 people');
  await groupRow.click();
  await expect(bob).toHaveURL(/chats\//);
  await expect(bob.getByText(plan)).toBeVisible();
  await expect(bob.getByRole('button', { name: 'Leave group' })).toBeVisible();

  await cara.getByRole('link', { name: 'Chats' }).click();
  await expect(cara.getByText(plan)).toHaveCount(0);
  await expect(cara.getByRole('button', { name: /Group chat/ })).toHaveCount(0);

  // Bob leaves; the frozen thread stays in his list marked Left.
  await bob.getByRole('button', { name: 'Leave group' }).click();
  const leaveSheet = bob.getByRole('dialog');
  await leaveSheet.getByRole('button', { name: 'Leave group' }).click();
  await expect(bob).toHaveURL(/chats\//);
  await expect(bob.getByText('You left this group. History is read-only until you rejoin.')).toBeVisible();
  await expect(bob.getByRole('button', { name: 'Rejoin' })).toBeVisible();

  // Messages sent after leave stay hidden until Bob rejoins.
  const afterLeave = 'Plan update after Bob left.';
  await author.getByPlaceholder('Write a message…').fill(afterLeave);
  await author.getByRole('button', { name: 'Send' }).click();
  await expect(author.getByText(afterLeave)).toBeVisible();
  await bob.reload();
  await expect(bob.getByText(plan)).toBeVisible();
  await expect(bob.getByText(afterLeave)).toHaveCount(0);

  await bob.getByRole('link', { name: 'Chats' }).click();
  const leftGroupRow = bob.getByRole('button', { name: /Group chat/ });
  await expect(leftGroupRow).toBeVisible();
  await expect(leftGroupRow).toContainText('Left');
  await leftGroupRow.click();
  await bob.getByRole('button', { name: 'Rejoin' }).click();
  await expect(bob.getByText(afterLeave)).toBeVisible({ timeout: 15_000 });
  await expect(bob.getByPlaceholder('Write a message…')).toBeEnabled();
});
