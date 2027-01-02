import { randomUUID } from 'node:crypto';
import { expect, test } from '@playwright/test';
import {
  assertLocalSupabase,
  createAdminClient,
  createConfirmedUserAccount,
  signIn,
} from './helpers/auth';

test.use({ viewport: { width: 1440, height: 900 } });
test.beforeAll(() => assertLocalSupabase());

async function createUserWithProfile(tag: string): Promise<{ id: string; email: string; handle: string }> {
  const account = await createConfirmedUserAccount(tag);
  const admin = createAdminClient();
  const handle = `${tag}-${randomUUID().slice(0, 6)}`.replace(/[^a-z0-9-]/gi, '').slice(0, 40);
  const { error } = await admin.from('profiles').insert({
    id: account.id,
    handle,
    languages: ['en'],
    area_label: 'Athens',
    locale: 'en',
  });
  if (error) throw error;
  return { ...account, handle };
}

async function addModerator(userId: string): Promise<void> {
  const { error } = await createAdminClient().from('moderation_allowlist').insert({ user_id: userId });
  if (error) throw error;
}

async function seedRestrictedTargetReport(input: {
  authorId: string;
  reporterId: string;
  text: string;
  tag: string;
}): Promise<{ cycleId: string }> {
  const admin = createAdminClient();
  const postId = randomUUID();
  const { error: postError } = await admin.from('posts').insert({
    id: postId,
    author_id: input.authorId,
    text: input.text,
    lang: 'en',
    nsfw: false,
    is_remote: true,
    status: 'open',
    expires_at: new Date(Date.now() + 86_400_000).toISOString(),
  });
  if (postError) throw postError;
  const cycleId = randomUUID();
  const { error: cycleError } = await admin.from('report_cycles').insert({
    id: cycleId,
    post_id: postId,
    opened_at: '2001-01-01T00:00:00Z',
  });
  if (cycleError) throw cycleError;
  const { error: reportError } = await admin.from('reports').insert({
    cycle_id: cycleId,
    reporter_id: input.reporterId,
    reason_code: 'spam',
    details: `Account report ${input.tag}`,
    created_at: '2001-01-01T00:00:00Z',
  });
  if (reportError) throw reportError;
  return { cycleId };
}

test('moderator suspends/lifts and bans/unbans report-linked user with full client lockout', async ({
  browser,
  page,
}) => {
  const moderator = await createUserWithProfile('account-mod');
  const target = await createUserWithProfile('account-target');
  const reporter = await createUserWithProfile('account-reporter');
  const tag = randomUUID().slice(0, 8);
  const postText = `Account restriction post ${tag}`;
  const { cycleId } = await seedRestrictedTargetReport({
    authorId: target.id,
    reporterId: reporter.id,
    text: postText,
    tag,
  });
  await addModerator(moderator.id);

  const targetCtx = await browser.newContext({ viewport: { width: 1440, height: 900 } });
  const targetPage = await targetCtx.newPage();
  await signIn(targetPage, target.email);
  await targetPage.goto('/deck');

  const reporterCtx = await browser.newContext({ viewport: { width: 1440, height: 900 } });
  const reporterPage = await reporterCtx.newPage();
  await signIn(reporterPage, reporter.email);
  await reporterPage.goto('/deck');
  await reporterPage.getByRole('button', { name: 'All' }).click();
  await reporterPage.getByRole('button', { name: 'List' }).click();
  await expect(reporterPage.getByText(postText)).toBeVisible({ timeout: 15_000 });

  await signIn(page, moderator.email);
  await page.goto('/moderation');
  const row = page.locator('li').filter({ hasText: cycleId }).first();
  await row.locator('button[aria-expanded]').click();
  await expect(row.getByText('Account standing:')).toContainText('Active');
  await row.getByRole('button', { name: 'Suspend account' }).click();
  let dialog = page.getByRole('dialog');
  await expect(dialog).toContainText('Suspend account?');
  await dialog.getByLabel('Suspension length').selectOption('7');
  await dialog.getByRole('button', { name: 'Suspend account' }).click();
  await expect(row.getByText('Account standing:')).toContainText('Suspended until', {
    timeout: 15_000,
  });
  await expect(row.getByRole('button', { name: 'Lift suspension' })).toBeVisible();

  await targetPage.getByRole('link', { name: 'Chats' }).click();
  await expect(targetPage).toHaveURL(/\/account-blocked$/, { timeout: 15_000 });
  await expect(targetPage.getByRole('heading', { name: 'Account suspended' })).toBeVisible();
  await expect(targetPage.getByText(/suspended until/)).toBeVisible();
  await expect(targetPage.getByRole('button', { name: 'Check access' })).toBeVisible();
  await expect(targetPage.getByRole('button', { name: 'Sign out' })).toBeVisible();
  await expect(targetPage.getByRole('button', { name: 'Delete my account' })).toBeVisible();
  await expect(reporterPage.getByText(postText)).toBeVisible();

  await row.getByRole('button', { name: 'Lift suspension' }).click();
  dialog = page.getByRole('dialog');
  await expect(dialog).toContainText('Lift suspension?');
  await dialog.getByRole('button', { name: 'Lift suspension' }).click();
  await expect(row.getByText('Account standing:')).toContainText('Active', {
    timeout: 15_000,
  });
  await targetPage.getByRole('button', { name: 'Check access' }).click();
  await expect(targetPage).toHaveURL(/\/deck$/, { timeout: 15_000 });
  await expect(targetPage.locator('header').getByText(`@${target.handle}`)).toBeVisible();

  await row.getByRole('button', { name: 'Ban account' }).click();
  dialog = page.getByRole('dialog');
  await expect(dialog).toContainText('Ban account?');
  await dialog.getByRole('button', { name: 'Ban account' }).click();
  await expect(row.getByText('Account standing:')).toContainText('Banned', {
    timeout: 15_000,
  });
  await expect(row.getByRole('button', { name: 'Unban account' })).toBeVisible();

  await targetPage.getByRole('link', { name: 'Chats' }).click();
  await expect(targetPage).toHaveURL(/\/account-blocked$/, { timeout: 15_000 });
  await expect(targetPage.getByRole('heading', { name: 'Account banned' })).toBeVisible();

  await row.getByRole('button', { name: 'Unban account' }).click();
  dialog = page.getByRole('dialog');
  await expect(dialog).toContainText('Unban account?');
  await dialog.getByRole('button', { name: 'Unban account' }).click();
  await expect(row.getByText('Account standing:')).toContainText('Active', {
    timeout: 15_000,
  });
  await targetPage.getByRole('button', { name: 'Check access' }).click();
  await expect(targetPage).toHaveURL(/\/deck$/, { timeout: 15_000 });

  await targetCtx.close();
  await reporterCtx.close();
});

test('banned user can delete account or sign out from blocked screen', async ({ browser }) => {
  const banned = await createUserWithProfile('account-banned-delete');
  const admin = createAdminClient();
  const { error } = await admin
    .from('account_restrictions')
    .insert({ user_id: banned.id, kind: 'banned', suspended_until: null });
  if (error) throw error;
  const ctx = await browser.newContext();
  const page = await ctx.newPage();
  await signIn(page, banned.email);
  await page.goto('/deck');
  await expect(page).toHaveURL(/\/account-blocked$/);
  await expect(page.getByRole('heading', { name: 'Account banned' })).toBeVisible();
  await page.getByRole('button', { name: 'Sign out' }).click();
  await expect(page).toHaveURL(/\/login$/);
  await page.goto('/deck');
  await expect(page).toHaveURL(/\/login$/);
  await ctx.close();

  const bannedDelete = await createUserWithProfile('account-banned-delete2');
  const insert = await admin
    .from('account_restrictions')
    .insert({ user_id: bannedDelete.id, kind: 'banned', suspended_until: null });
  if (insert.error) throw insert.error;
  const deleteCtx = await browser.newContext();
  const deletePage = await deleteCtx.newPage();
  await signIn(deletePage, bannedDelete.email);
  await deletePage.goto('/deck');
  await expect(deletePage).toHaveURL(/\/account-blocked$/);
  await deletePage.getByRole('button', { name: 'Delete my account' }).click();
  const dialog = deletePage.getByRole('dialog');
  await expect(dialog).toContainText('Delete your account?');
  await dialog.getByRole('button', { name: 'Delete account' }).click();
  await expect(deletePage).toHaveURL(/\/login$/, { timeout: 15_000 });
  await deleteCtx.close();
});
