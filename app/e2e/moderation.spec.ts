import { randomUUID } from 'node:crypto';
import { expect, test } from '@playwright/test';
import {
  assertLocalSupabase,
  createAdminClient,
  createConfirmedUserAccount,
  signIn,
} from './helpers/auth';

test.use({ viewport: { width: 1440, height: 900 } });
test.beforeAll(async () => {
  assertLocalSupabase();
  // Keep paginated inbox assertions deterministic across repeated local E2E runs.
  const admin = createAdminClient();
  const emailCleanup = await admin.from('moderation_emails').delete().not('id', 'is', null);
  if (emailCleanup.error) throw emailCleanup.error;
  const { error } = await admin.from('report_cycles').delete().not('id', 'is', null);
  if (error) throw error;
});

interface TestUser {
  id: string;
  email: string;
  handle: string;
}

async function createUserWithProfile(tag: string): Promise<TestUser> {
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

async function seedPostReport(input: {
  authorId: string;
  reporterId: string;
  text: string;
  openedAt: string;
  closedAt?: string | null;
}): Promise<{ postId: string; cycleId: string }> {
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
    opened_at: input.openedAt,
    closed_at: input.closedAt ?? null,
    resolution: input.closedAt ? 'dismissed' : null,
  });
  if (cycleError) throw cycleError;

  const { error: reportError } = await admin.from('reports').insert({
    cycle_id: cycleId,
    reporter_id: input.reporterId,
    reason_code: 'spam',
    details: `E2E post report: ${input.text}`,
    created_at: input.openedAt,
  });
  if (reportError) throw reportError;
  return { postId, cycleId };
}

async function seedDirectThread(input: {
  postId: string;
  authorId: string;
  viewerId: string;
  messageBody: string;
}): Promise<string> {
  const admin = createAdminClient();
  const threadId = randomUUID();
  const directKey = [input.authorId, input.viewerId].sort().join(':');
  const { error: threadError } = await admin.from('threads').insert({
    id: threadId,
    post_id: input.postId,
    kind: 'direct',
    created_by: input.authorId,
    direct_key: directKey,
  });
  if (threadError) throw threadError;
  const { error: participantError } = await admin.from('thread_participants').insert([
    { thread_id: threadId, user_id: input.authorId, role: 'member' },
    { thread_id: threadId, user_id: input.viewerId, role: 'member' },
  ]);
  if (participantError) throw participantError;
  const { error: messageError } = await admin.from('messages').insert({
    thread_id: threadId,
    sender_id: input.authorId,
    body: input.messageBody,
  });
  if (messageError) throw messageError;
  return threadId;
}

async function seedMessageReport(input: {
  authorId: string;
  reporterId: string;
  tag: string;
  openedAt: string;
  targetLatest?: boolean;
}): Promise<{
  cycleId: string;
  threadId: string;
  targetBody: string;
  beforeBodies: string[];
  afterBodies: string[];
}> {
  const admin = createAdminClient();
  const postId = randomUUID();
  const { error: postError } = await admin.from('posts').insert({
    id: postId,
    author_id: input.authorId,
    text: `Linked post for message report ${input.tag}`,
    lang: 'en',
    nsfw: false,
    is_remote: true,
    status: 'open',
    expires_at: new Date(Date.now() + 86_400_000).toISOString(),
  });
  if (postError) throw postError;

  const threadId = randomUUID();
  const directKey = [input.authorId, input.reporterId].sort().join(':');
  const { error: threadError } = await admin.from('threads').insert({
    id: threadId,
    post_id: postId,
    kind: 'direct',
    created_by: input.authorId,
    direct_key: directKey,
  });
  if (threadError) throw threadError;

  const { error: participantError } = await admin.from('thread_participants').insert([
    { thread_id: threadId, user_id: input.authorId, role: 'member' },
    { thread_id: threadId, user_id: input.reporterId, role: 'member' },
  ]);
  if (participantError) throw participantError;

  const beforeBodies = [
    `Context before three ${input.tag}`,
    `Context before two ${input.tag}`,
    `Context before one ${input.tag}`,
  ];
  const targetBody = `Reported message target ${input.tag}`;
  const afterBodies = [
    `Context after one ${input.tag}`,
    `Context after two ${input.tag}`,
    `Context after three ${input.tag}`,
  ];
  const base = Date.now();
  const targetId = randomUUID();
  const spec: Array<{ body: string; minutes: number; id?: string }> = [
    { body: beforeBodies[0], minutes: -6 },
    { body: beforeBodies[1], minutes: -5 },
    { body: beforeBodies[2], minutes: -4 },
  ];
  if (input.targetLatest) {
    spec.push({ body: targetBody, minutes: 0, id: targetId });
  } else {
    spec.push(
      { body: targetBody, minutes: -3, id: targetId },
      { body: afterBodies[0], minutes: -2 },
      { body: afterBodies[1], minutes: -1 },
      { body: afterBodies[2], minutes: 0 },
    );
  }
  const rows = spec.map((item) => ({
    id: item.id ?? randomUUID(),
    thread_id: threadId,
    sender_id: input.authorId,
    body: item.body,
    created_at: new Date(base + item.minutes * 60_000).toISOString(),
  }));
  const { error: messageError } = await admin.from('messages').insert(rows);
  if (messageError) throw messageError;

  const cycleId = randomUUID();
  const { error: cycleError } = await admin.from('report_cycles').insert({
    id: cycleId,
    message_id: targetId,
    opened_at: input.openedAt,
  });
  if (cycleError) throw cycleError;

  const { error: reportError } = await admin.from('reports').insert({
    cycle_id: cycleId,
    reporter_id: input.reporterId,
    reason_code: 'harassment',
    details: `E2E message report: ${input.tag}`,
    created_at: input.openedAt,
  });
  if (reportError) throw reportError;

  return { cycleId, threadId, targetBody, beforeBodies, afterBodies };
}

test('unauthenticated visitor is sent to login through root', async ({ page }) => {
  await page.goto('/moderation');
  await expect(page).toHaveURL(/\/login$/, { timeout: 15_000 });
});

test('signed-in non-moderator sees the same Not Found screen as an unknown path', async ({ page }) => {
  const user = await createUserWithProfile('mod-nonmod');
  await signIn(page, user.email);

  await page.goto('/moderation');
  await expect(page.getByRole('heading', { name: 'Not found' })).toBeVisible({ timeout: 15_000 });
  await expect(page).toHaveURL(/\/moderation$/);
  await expect(page.getByText('Report inbox')).toHaveCount(0);

  await page.goto('/gibberish');
  await expect(page.getByRole('heading', { name: 'Not found' })).toBeVisible();
});

test('moderator can inspect, copy, refresh, and loses access when revoked', async ({ page }) => {
  const moderator = await createUserWithProfile('moderator-e2e');
  const author = await createUserWithProfile('mod-report-author');
  const reporter = await createUserWithProfile('mod-report-reporter');
  const reporterTwo = await createUserWithProfile('mod-report-reporter2');
  const tag = randomUUID().slice(0, 8);

  const postReport = await seedPostReport({
    authorId: author.id,
    reporterId: reporter.id,
    text: `Moderation post target ${tag}`,
    openedAt: '2001-01-01T00:00:00Z',
  });
  const messageReport = await seedMessageReport({
    authorId: author.id,
    reporterId: reporterTwo.id,
    tag,
    openedAt: '2001-01-02T00:00:00Z',
  });
  await seedPostReport({
    authorId: author.id,
    reporterId: reporter.id,
    text: `Irrelevant closed report ${tag}`,
    openedAt: '2000-12-31T00:00:00Z',
    closedAt: '2001-01-03T00:00:00Z',
  });
  await addModerator(moderator.id);
  await page.context().grantPermissions(['clipboard-read', 'clipboard-write']);

  await signIn(page, moderator.email);
  await page.goto('/moderation');
  await expect(page.getByRole('heading', { name: 'Report inbox' })).toBeVisible({ timeout: 15_000 });

  const postRow = page.locator('li').filter({ hasText: postReport.cycleId }).first();
  await postRow.locator('button[aria-expanded]').click();
  await expect(postRow.getByText(`Moderation post target ${tag}`, { exact: true })).toBeVisible();
  await expect(postRow.getByText(`@${reporter.handle}`)).toBeVisible();
  await expect(postRow.getByText(`E2E post report: Moderation post target ${tag}`)).toBeVisible();
  await expect(postRow.getByRole('button', { name: 'Hide post' })).toBeVisible();
  await expect(postRow.getByRole('button', { name: 'Dismiss reports' })).toBeVisible();
  await expect(postRow.getByRole('button', { name: 'Mark actioned' })).toBeVisible();
  await postRow.getByRole('button', { name: 'Copy Cycle ID' }).click();
  expect(await page.evaluate(() => navigator.clipboard.readText())).toBe(postReport.cycleId);
  await expect(page.getByText(`Irrelevant closed report ${tag}`)).toHaveCount(0);

  const messageRow = page.locator('li').filter({ hasText: messageReport.cycleId }).first();
  await messageRow.locator('button[aria-expanded]').click();
  await expect(messageRow.getByText(messageReport.targetBody)).toBeVisible();
  await expect(messageRow.getByText(`Context before one ${tag}`)).toBeVisible();
  await expect(messageRow.getByText(`Context after one ${tag}`)).toBeVisible();
  await expect(messageRow.getByText('Reported message', { exact: true })).toBeVisible();
  await expect(messageRow.getByText(`Linked post for message report ${tag}`)).toBeVisible();
  await expect(messageRow.getByRole('button', { name: 'Dismiss reports' })).toBeVisible();
  await expect(messageRow.getByRole('button', { name: 'Mark actioned' })).toBeVisible();
  await expect(messageRow.getByRole('button', { name: 'Hide message' })).toBeVisible();
  await expect(messageRow.getByRole('button', { name: /hide post|restore post/i })).toHaveCount(0);
  await expect(messageRow.getByRole('button', { name: 'Suspend account' })).toBeVisible();
  await expect(messageRow.getByRole('button', { name: 'Ban account' })).toBeVisible();
  await expect(messageRow.getByRole('button', { name: 'Warn user' })).toBeVisible();
  await expect(messageRow.getByText('No emails for this cycle.')).toBeVisible();

  const refreshedCycle = await seedPostReport({
    authorId: author.id,
    reporterId: reporter.id,
    text: `Refreshed moderation post ${tag}`,
    openedAt: '2000-01-01T00:00:00Z',
  });
  await page.getByRole('button', { name: 'Refresh' }).click();
  await expect(page.locator('li').filter({ hasText: refreshedCycle.cycleId }).first()).toBeVisible();

  const admin = createAdminClient();
  const { error: revokeError } = await admin
    .from('moderation_allowlist')
    .delete()
    .eq('user_id', moderator.id);
  if (revokeError) throw revokeError;
  await page.getByRole('button', { name: 'Refresh' }).click();
  await expect(page.getByRole('heading', { name: 'Not found' })).toBeVisible({ timeout: 15_000 });
  await expect(page.getByText('Report inbox')).toHaveCount(0);
});

test('moderator confirms resolution outcomes and cancellation keeps the cycle', async ({ page }) => {
  const moderator = await createUserWithProfile('moderator-actions');
  const author = await createUserWithProfile('mod-action-author');
  const reporter = await createUserWithProfile('mod-action-reporter');
  const tag = randomUUID().slice(0, 8);
  const postReport = await seedPostReport({
    authorId: author.id,
    reporterId: reporter.id,
    text: `Resolve post target ${tag}`,
    openedAt: '2001-01-01T00:00:00Z',
  });
  const messageReport = await seedMessageReport({
    authorId: author.id,
    reporterId: reporter.id,
    tag,
    openedAt: '2001-01-02T00:00:00Z',
  });
  await addModerator(moderator.id);

  await signIn(page, moderator.email);
  await page.goto('/moderation');
  await expect(page.getByRole('heading', { name: 'Report inbox' })).toBeVisible({ timeout: 15_000 });

  const postRow = page.locator('li').filter({ hasText: postReport.cycleId }).first();
  await postRow.locator('button[aria-expanded]').click();
  await postRow.getByRole('button', { name: 'Dismiss reports' }).click();
  let dialog = page.getByRole('dialog');
  await expect(dialog).toContainText('Dismiss report cycle?');
  await dialog.getByRole('button', { name: 'Cancel' }).click();
  await expect(page.getByRole('dialog')).toHaveCount(0);
  await expect(postRow).toBeVisible();

  await postRow.getByRole('button', { name: 'Mark actioned' }).click();
  dialog = page.getByRole('dialog');
  await expect(dialog).toContainText('Mark report cycle actioned?');
  await dialog.getByRole('button', { name: 'Mark actioned' }).click();
  await expect(page.locator('li').filter({ hasText: postReport.cycleId })).toHaveCount(0);

  const messageRow = page.locator('li').filter({ hasText: messageReport.cycleId }).first();
  await messageRow.locator('button[aria-expanded]').click();
  await messageRow.getByRole('button', { name: 'Dismiss reports' }).click();
  dialog = page.getByRole('dialog');
  await dialog.getByRole('button', { name: 'Dismiss reports' }).click();
  await expect(page.locator('li').filter({ hasText: messageReport.cycleId })).toHaveCount(0);
});

test('hidden post disappears for users, keeps existing chat writable, and restores from My Posts state', async ({
  browser,
  page,
}) => {
  const moderator = await createUserWithProfile('moderator-hide-ui');
  const author = await createUserWithProfile('mod-hide-author');
  const viewer = await createUserWithProfile('mod-hide-viewer');
  const reporter = await createUserWithProfile('mod-hide-reporter');
  const tag = randomUUID().slice(0, 8);
  const postText = `Hidden UI post target ${tag}`;
  const postReport = await seedPostReport({
    authorId: author.id,
    reporterId: reporter.id,
    text: postText,
    openedAt: '2001-01-01T00:00:00Z',
  });
  const threadId = await seedDirectThread({
    postId: postReport.postId,
    authorId: author.id,
    viewerId: viewer.id,
    messageBody: `Existing thread message ${tag}`,
  });
  await addModerator(moderator.id);

  const viewerCtx = await browser.newContext({ viewport: { width: 1440, height: 900 } });
  const viewerPage = await viewerCtx.newPage();
  await signIn(viewerPage, viewer.email);
  await viewerPage.goto('/deck');
  await viewerPage.getByRole('button', { name: 'All' }).click();
  await viewerPage.getByRole('button', { name: 'List' }).click();
  await expect(viewerPage.getByText(postText)).toBeVisible({ timeout: 15_000 });

  const authorCtx = await browser.newContext({ viewport: { width: 1440, height: 900 } });
  const authorPage = await authorCtx.newPage();
  await signIn(authorPage, author.email);
  await authorPage.goto('/posts/mine');
  const authorRow = authorPage.locator('li').filter({ hasText: postText }).first();
  await expect(authorRow).toBeVisible({ timeout: 15_000 });
  await expect(authorRow.getByRole('button', { name: 'Close post' })).toBeVisible();
  await expect(authorRow.getByRole('button', { name: 'Remove NSFW mark' }).or(authorRow.getByRole('button', { name: 'Mark as NSFW' }))).toBeVisible();

  await signIn(page, moderator.email);
  await page.goto('/moderation');
  const postRow = page.locator('li').filter({ hasText: postReport.cycleId }).first();
  await postRow.locator('button[aria-expanded]').click();
  await postRow.getByRole('button', { name: 'Hide post' }).click();
  let dialog = page.getByRole('dialog');
  await expect(dialog).toContainText('Hide this post?');
  await dialog.getByRole('button', { name: 'Hide post' }).click();
  await expect(postRow.getByText('Hidden by moderation')).toBeVisible({ timeout: 15_000 });
  await expect(postRow.getByRole('button', { name: 'Restore post' })).toBeVisible();

  await viewerPage.goto('/deck');
  await viewerPage.getByRole('button', { name: 'All' }).click();
  await viewerPage.getByRole('button', { name: 'List' }).click();
  await viewerPage.waitForTimeout(700);
  await expect(viewerPage.getByText(postText)).toHaveCount(0);

  await viewerPage.goto(`/chats/${threadId}`);
  await expect(viewerPage.getByText('Post unavailable').first()).toBeVisible({ timeout: 15_000 });
  const input = viewerPage.getByPlaceholder('Write a message…');
  await expect(input).toBeEnabled();
  await input.fill(`Message while hidden ${tag}`);
  await viewerPage.getByRole('button', { name: 'Send' }).click();
  await expect(viewerPage.getByText(`Message while hidden ${tag}`)).toBeVisible();

  await authorPage.reload();
  const hiddenAuthorRow = authorPage.locator('li').filter({ hasText: postText }).first();
  await expect(hiddenAuthorRow.getByText('Removed by moderation')).toBeVisible({ timeout: 15_000 });
  await expect(hiddenAuthorRow.getByRole('button', { name: 'Open chats' })).toBeVisible();
  await expect(hiddenAuthorRow.getByRole('button', { name: 'Close post' })).toHaveCount(0);
  await expect(hiddenAuthorRow.getByRole('button', { name: /NSFW/ })).toHaveCount(0);
  await expect(hiddenAuthorRow.getByRole('button', { name: 'Group chat' })).toHaveCount(0);

  await page.goto('/moderation');
  const restoreRow = page.locator('li').filter({ hasText: postReport.cycleId }).first();
  await restoreRow.locator('button[aria-expanded]').click();
  await restoreRow.getByRole('button', { name: 'Restore post' }).click();
  dialog = page.getByRole('dialog');
  await expect(dialog).toContainText('Restore this post?');
  await dialog.getByRole('button', { name: 'Restore post' }).click();
  await expect(restoreRow.getByText('Visible')).toBeVisible({ timeout: 15_000 });

  await viewerPage.goto('/deck');
  await viewerPage.getByRole('button', { name: 'All' }).click();
  await viewerPage.getByRole('button', { name: 'List' }).click();
  await expect(viewerPage.getByText(postText)).toBeVisible({ timeout: 15_000 });

  await authorPage.reload();
  const restoredAuthorRow = authorPage.locator('li').filter({ hasText: postText }).first();
  await expect(restoredAuthorRow.getByText('Removed by moderation')).toHaveCount(0);
  await expect(restoredAuthorRow.getByRole('button', { name: 'Close post' })).toBeVisible();

  await viewerCtx.close();
  await authorCtx.close();
});

test('hidden message shows tombstones in chat history and preview, then restores', async ({
  browser,
  page,
}) => {
  const moderator = await createUserWithProfile('moderator-hide-message');
  const author = await createUserWithProfile('msg-hide-author');
  const viewer = await createUserWithProfile('msg-hide-viewer');
  const tag = randomUUID().slice(0, 8);
  const messageReport = await seedMessageReport({
    authorId: author.id,
    reporterId: viewer.id,
    tag,
    openedAt: '2001-01-01T00:00:00Z',
    targetLatest: true,
  });
  await addModerator(moderator.id);

  const viewerCtx = await browser.newContext({ viewport: { width: 1440, height: 900 } });
  const viewerPage = await viewerCtx.newPage();
  await signIn(viewerPage, viewer.email);
  await viewerPage.goto(`/chats/${messageReport.threadId}`);
  await expect(viewerPage.getByText(messageReport.targetBody)).toBeVisible({
    timeout: 15_000,
  });

  await signIn(page, moderator.email);
  await page.goto('/moderation');
  let row = page.locator('li').filter({ hasText: messageReport.cycleId }).first();
  await row.locator('button[aria-expanded]').click();
  await row.getByRole('button', { name: 'Hide message' }).click();
  let dialog = page.getByRole('dialog');
  await expect(dialog).toContainText('Hide this message?');
  await dialog.getByRole('button', { name: 'Hide message' }).click();
  await expect(row.getByText('Hidden by moderation').first()).toBeVisible({
    timeout: 15_000,
  });
  await expect(row.getByRole('button', { name: 'Restore message' })).toBeVisible();

  await viewerPage.reload();
  const tombstone = viewerPage.getByText('Message removed by moderation');
  await expect(tombstone).toBeVisible({ timeout: 15_000 });
  await expect(viewerPage.getByText(messageReport.targetBody)).toHaveCount(0);
  await expect(
    tombstone.locator('xpath=..').getByRole('button', { name: 'Report' }),
  ).toHaveCount(0);

  await viewerPage.goto('/chats');
  await expect(viewerPage.getByText('Message removed', { exact: true })).toBeVisible();
  await expect(viewerPage.getByText(messageReport.targetBody)).toHaveCount(0);

  await viewerPage.goto(`/chats/${messageReport.threadId}`);
  const input = viewerPage.getByPlaceholder('Write a message…');
  await expect(input).toBeEnabled();
  await input.fill(`Message while hidden ${tag}`);
  await viewerPage.getByRole('button', { name: 'Send' }).click();
  await expect(viewerPage.getByText(`Message while hidden ${tag}`)).toBeVisible();

  await page.goto('/moderation');
  row = page.locator('li').filter({ hasText: messageReport.cycleId }).first();
  await row.locator('button[aria-expanded]').click();
  await row.getByRole('button', { name: 'Restore message' }).click();
  dialog = page.getByRole('dialog');
  await expect(dialog).toContainText('Restore this message?');
  await dialog.getByRole('button', { name: 'Restore message' }).click();
  await expect(row.getByText('Visible')).toBeVisible({ timeout: 15_000 });

  await viewerPage.reload();
  await expect(viewerPage.getByText(messageReport.targetBody)).toBeVisible({
    timeout: 15_000,
  });
  await expect(viewerPage.getByText('Message removed by moderation')).toHaveCount(0);

  await viewerCtx.close();
});
