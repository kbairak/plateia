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
  const admin = createAdminClient();
  const emailCleanup = await admin.from('moderation_emails').delete().not('id', 'is', null);
  if (emailCleanup.error) throw emailCleanup.error;
  const cycleCleanup = await admin.from('report_cycles').delete().not('id', 'is', null);
  if (cycleCleanup.error) throw cycleCleanup.error;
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
  const { error } = await createAdminClient()
    .from('moderation_allowlist')
    .insert({ user_id: userId });
  if (error) throw error;
}

async function seedPostReport(input: {
  authorId: string;
  reporterIds: string[];
  text: string;
  openedAt: string;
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
  });
  if (cycleError) throw cycleError;
  const { error: reportError } = await admin.from('reports').insert(
    input.reporterIds.map((reporterId, index) => ({
      cycle_id: cycleId,
      reporter_id: reporterId,
      reason_code: 'spam',
      details: `E2E email report ${index}`,
      created_at: input.openedAt,
    })),
  );
  if (reportError) throw reportError;
  return { postId, cycleId };
}

async function seedMessageReport(input: {
  authorId: string;
  reporterId: string;
  body: string;
  openedAt: string;
}): Promise<{ cycleId: string }> {
  const admin = createAdminClient();
  const threadId = randomUUID();
  const directKey = [input.authorId, input.reporterId].sort().join(':');
  const { error: threadError } = await admin.from('threads').insert({
    id: threadId,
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
  const messageId = randomUUID();
  const { error: messageError } = await admin.from('messages').insert({
    id: messageId,
    thread_id: threadId,
    sender_id: input.authorId,
    body: input.body,
    created_at: input.openedAt,
  });
  if (messageError) throw messageError;
  const cycleId = randomUUID();
  const { error: cycleError } = await admin.from('report_cycles').insert({
    id: cycleId,
    message_id: messageId,
    opened_at: input.openedAt,
  });
  if (cycleError) throw cycleError;
  const { error: reportError } = await admin.from('reports').insert({
    cycle_id: cycleId,
    reporter_id: input.reporterId,
    reason_code: 'harassment',
    details: 'E2E message email report',
    created_at: input.openedAt,
  });
  if (reportError) throw reportError;
  return { cycleId };
}

async function updateOutbox(cycleId: string, values: Record<string, unknown>): Promise<void> {
  const { error } = await createAdminClient()
    .from('moderation_emails')
    .update(values)
    .eq('cycle_id', cycleId);
  if (error) throw error;
}

test('reporter emails, focused status, filters, and failed-email retry', async ({ page }) => {
  const moderator = await createUserWithProfile('mail-mod');
  const author = await createUserWithProfile('mail-author');
  const reporterOne = await createUserWithProfile('mail-rep1');
  const reporterTwo = await createUserWithProfile('mail-rep2');
  const tag = randomUUID().slice(0, 8);
  const resolvedCycle = await seedPostReport({
    authorId: author.id,
    reporterIds: [reporterOne.id, reporterTwo.id],
    text: `Email reporter target ${tag}`,
    openedAt: '2002-01-01T00:00:00Z',
  });
  const openCycle = await seedPostReport({
    authorId: author.id,
    reporterIds: [reporterOne.id],
    text: `No-email target ${tag}`,
    openedAt: '2002-01-02T00:00:00Z',
  });
  await addModerator(moderator.id);

  await signIn(page, moderator.email);
  await page.goto('/moderation');
  await expect(page.getByRole('heading', { name: 'Report inbox' })).toBeVisible({
    timeout: 15_000,
  });

  const resolvedRow = page.locator('li').filter({ hasText: resolvedCycle.cycleId }).first();
  await resolvedRow.locator('button[aria-expanded]').click();
  await resolvedRow.getByRole('button', { name: 'Dismiss reports' }).click();
  const dialog = page.getByRole('dialog');
  const emailCheckbox = dialog.getByRole('checkbox', { name: 'Also email the 2 reporters' });
  await expect(emailCheckbox).not.toBeChecked();
  await emailCheckbox.check();
  await dialog.getByRole('button', { name: 'Dismiss reports' }).click();

  await expect(page.getByText('Cycle resolved. 2 emails queued.')).toBeVisible({
    timeout: 15_000,
  });
  await page.getByRole('button', { name: 'View email status' }).click();
  const focused = page.getByRole('region', { name: 'Focused cycle' });
  await expect(focused).toBeVisible();
  await expect(page.getByLabel('Email status')).toHaveValue('attention');
  const focusedEmails = focused.locator('section').filter({
    has: page.getByRole('heading', { name: 'Emails', exact: true }),
  });
  await expect(focusedEmails).toContainText(`@${reporterOne.handle}`);
  await expect(focusedEmails).toContainText(`@${reporterTwo.handle}`);
  await expect(focusedEmails.getByText('Reporter update', { exact: true })).toHaveCount(2);
  await expect(focusedEmails.getByText('Queued', { exact: true })).toHaveCount(2);
  await expect(page.getByText('No matching reports.')).toBeVisible();

  await page.getByLabel('Cycle status').selectOption('all');
  await expect(page.getByLabel('Cycle status')).toHaveValue('all');
  const allResolvedRow = page.locator('li').filter({ hasText: resolvedCycle.cycleId }).first();
  await expect(allResolvedRow).toBeVisible();
  await expect(allResolvedRow.getByText('Dismissed')).toBeVisible();
  await expect(allResolvedRow.getByText('Email pending')).toBeVisible();
  await expect(allResolvedRow.locator('button[aria-expanded]')).toHaveAttribute(
    'aria-expanded',
    'false',
  );

  await page.getByLabel('Cycle status').selectOption('dismissed');
  await expect(page.locator('li').filter({ hasText: resolvedCycle.cycleId })).toHaveCount(1);
  await page.getByLabel('Cycle status').selectOption('actioned');
  await expect(page.getByText('No matching reports.')).toBeVisible();
  await page.getByLabel('Cycle status').selectOption('all');
  await page.getByLabel('Email status').selectOption('any');

  const anyResolvedRow = page.locator('li').filter({ hasText: resolvedCycle.cycleId }).first();
  await expect(anyResolvedRow).toBeVisible();
  await anyResolvedRow.locator('button[aria-expanded]').click();
  const bodyText = await page.locator('body').innerText();
  expect(bodyText).not.toContain(reporterOne.email);
  expect(bodyText).not.toContain(reporterTwo.email);
  expect(bodyText).not.toContain(author.email);

  await updateOutbox(resolvedCycle.cycleId, {
    status: 'failed',
    last_error: 'provider_timeout',
    attempts: 2,
  });
  await page.getByLabel('Email status').selectOption('failed');
  await page.getByRole('button', { name: 'Refresh' }).click();
  const failedRow = page.locator('li').filter({ hasText: resolvedCycle.cycleId }).first();
  await expect(failedRow).toBeVisible({ timeout: 15_000 });
  await expect(failedRow.getByText('Email failed')).toBeVisible();
  await failedRow.locator('button[aria-expanded]').click();
  const failedEmails = failedRow.locator('section').filter({
    has: page.getByRole('heading', { name: 'Emails', exact: true }),
  });
  await expect(failedEmails.getByText('Failed', { exact: true })).toHaveCount(2);
  await expect(failedEmails.getByText('2 attempts', { exact: true })).toHaveCount(2);
  await expect(failedEmails.getByText('provider_timeout')).toHaveCount(2);
  await failedEmails.getByRole('button', { name: 'Retry' }).first().click();
  await expect(failedEmails.getByRole('button', { name: 'Retry' })).toHaveCount(1, {
    timeout: 15_000,
  });
  await failedEmails.getByRole('button', { name: 'Retry' }).click();
  await expect(page.getByText('No matching reports.')).toBeVisible({ timeout: 15_000 });
  const { data: queuedRows, error: queuedError } = await createAdminClient()
    .from('moderation_emails')
    .select('status, attempts, last_error')
    .eq('cycle_id', resolvedCycle.cycleId);
  if (queuedError) throw queuedError;
  expect(queuedRows).toHaveLength(2);
  expect(queuedRows?.every((row) => row.status === 'queued' && row.attempts === 2)).toBe(true);
  expect(queuedRows?.every((row) => row.last_error === null)).toBe(true);

  await page.getByLabel('Email status').selectOption('attention');
  const attentionRow = page.locator('li').filter({ hasText: resolvedCycle.cycleId }).first();
  await expect(attentionRow).toBeVisible({ timeout: 15_000 });
  await expect(attentionRow.getByText('Email pending')).toBeVisible();
  await updateOutbox(resolvedCycle.cycleId, {
    status: 'accepted',
    last_error: null,
    accepted_at: new Date().toISOString(),
  });
  await page.getByLabel('Email status').selectOption('accepted');
  await page.getByRole('button', { name: 'Refresh' }).click();
  const acceptedRow = page.locator('li').filter({ hasText: resolvedCycle.cycleId }).first();
  await expect(acceptedRow).toBeVisible({ timeout: 15_000 });
  await expect(acceptedRow.getByText('Email accepted')).toBeVisible();
  const acceptedBody = await page.locator('body').innerText();
  expect(acceptedBody).not.toContain('Delivered');

  await page.getByLabel('Email status').selectOption('failed');
  await expect(page.getByText('No matching reports.')).toBeVisible();
  await page.getByLabel('Email status').selectOption('none');
  const openRow = page.locator('li').filter({ hasText: openCycle.cycleId }).first();
  await expect(openRow).toBeVisible({ timeout: 15_000 });
  await expect(openRow.getByText('Email pending')).toHaveCount(0);
  await expect(page.locator('li').filter({ hasText: resolvedCycle.cycleId })).toHaveCount(0);
});

test('optional author/user emails, warning once, and account emails', async ({ page }) => {
  const moderator = await createUserWithProfile('mail-actions-mod');
  const author = await createUserWithProfile('mail-actions-author');
  const reporter = await createUserWithProfile('mail-actions-reporter');
  const tag = randomUUID().slice(0, 8);
  const postText = `Action email post target ${tag}`;
  const messageText = `Action email message target ${tag}`;
  const postCycle = await seedPostReport({
    authorId: author.id,
    reporterIds: [reporter.id],
    text: postText,
    openedAt: '2002-02-02T00:00:00Z',
  });
  const messageCycle = await seedMessageReport({
    authorId: author.id,
    reporterId: reporter.id,
    body: messageText,
    openedAt: '2002-02-01T00:00:00Z',
  });
  await addModerator(moderator.id);

  await signIn(page, moderator.email);
  await page.goto('/moderation');
  await expect(page.getByRole('heading', { name: 'Report inbox' })).toBeVisible({
    timeout: 15_000,
  });

  const messageRow = page.locator('li').filter({ hasText: messageCycle.cycleId }).first();
  await messageRow.locator('button[aria-expanded]').click();
  await messageRow.getByRole('button', { name: 'Hide message' }).click();
  let dialog = page.getByRole('dialog');
  const senderCheckbox = dialog.getByRole('checkbox', { name: 'Also email the sender' });
  await expect(senderCheckbox).not.toBeChecked();
  await senderCheckbox.check();
  await dialog.getByRole('button', { name: 'Hide message' }).click();
  await expect(messageRow.getByText('Hidden by moderation').first()).toBeVisible({
    timeout: 15_000,
  });
  const admin = createAdminClient();
  const messageEmails = await admin
    .from('moderation_emails')
    .select('recipient_user_id, kind, template_key, text_body, status')
    .eq('cycle_id', messageCycle.cycleId);
  if (messageEmails.error) throw messageEmails.error;
  expect(messageEmails.data).toHaveLength(1);
  expect(messageEmails.data[0]).toMatchObject({
    recipient_user_id: author.id,
    kind: 'author_action',
    template_key: 'message_hidden',
    status: 'queued',
  });
  expect(messageEmails.data[0].text_body).toContain(messageText);

  const postRow = page.locator('li').filter({ hasText: postCycle.cycleId }).first();
  await postRow.locator('button[aria-expanded]').click();
  await postRow.getByRole('button', { name: 'Hide post' }).click();
  dialog = page.getByRole('dialog');
  const authorCheckbox = dialog.getByRole('checkbox', { name: 'Also email the author' });
  await expect(authorCheckbox).not.toBeChecked();
  await authorCheckbox.check();
  await dialog.getByRole('button', { name: 'Hide post' }).click();
  await expect(postRow.getByText('Hidden by moderation')).toBeVisible({ timeout: 15_000 });

  await postRow.getByRole('button', { name: 'Warn user' }).click();
  dialog = page.getByRole('dialog');
  await expect(dialog.getByText('Warn this user?')).toBeVisible();
  await expect(dialog.getByRole('checkbox')).toHaveCount(0);
  await dialog.getByRole('button', { name: 'Send warning' }).click();
  await expect(page.getByText('Warning email queued.')).toBeVisible({ timeout: 15_000 });
  await expect(postRow.getByRole('button', { name: 'Warn user' })).toHaveCount(0);

  await postRow.getByRole('button', { name: 'Suspend account' }).click();
  dialog = page.getByRole('dialog');
  await dialog.getByLabel('Suspension length').selectOption('3');
  const suspendCheckbox = dialog.getByRole('checkbox', { name: 'Also email the user' });
  await expect(suspendCheckbox).not.toBeChecked();
  await suspendCheckbox.check();
  await dialog.getByRole('button', { name: 'Suspend account' }).click();
  await expect(postRow.getByRole('button', { name: 'Lift suspension' })).toBeVisible({
    timeout: 15_000,
  });

  await postRow.getByRole('button', { name: 'Ban account' }).click();
  dialog = page.getByRole('dialog');
  const banCheckbox = dialog.getByRole('checkbox', { name: 'Also email the user' });
  await expect(banCheckbox).not.toBeChecked();
  await banCheckbox.check();
  await dialog.getByRole('button', { name: 'Ban account' }).click();
  await expect(postRow.getByRole('button', { name: 'Unban account' })).toBeVisible({
    timeout: 15_000,
  });

  const postEmails = await admin
    .from('moderation_emails')
    .select('template_key, recipient_user_id, text_body, status')
    .eq('cycle_id', postCycle.cycleId)
    .order('created_at', { ascending: true });
  if (postEmails.error) throw postEmails.error;
  expect(postEmails.data).toHaveLength(4);
  expect(postEmails.data?.map((row) => row.template_key).sort()).toEqual([
    'account_banned',
    'account_suspended',
    'post_hidden',
    'user_warning',
  ]);
  expect(postEmails.data?.every((row) => row.recipient_user_id === author.id)).toBe(true);
  expect(postEmails.data?.every((row) => row.status === 'queued')).toBe(true);
  const hiddenEmail = postEmails.data?.find((row) => row.template_key === 'post_hidden');
  expect(hiddenEmail?.text_body).toContain(postText);
  const suspendedEmail = postEmails.data?.find((row) => row.template_key === 'account_suspended');
  expect(suspendedEmail?.text_body).toMatch(
    /has been suspended until \d{4}-\d{2}-\d{2} \d{2}:\d{2}:\d{2} UTC/,
  );
  const bannedEmail = postEmails.data?.find((row) => row.template_key === 'account_banned');
  expect(bannedEmail?.text_body).toContain('banned indefinitely');

  const warningActions = await admin
    .from('moderation_actions')
    .select('id')
    .eq('action_type', 'warn_user')
    .eq('cycle_id', postCycle.cycleId);
  if (warningActions.error) throw warningActions.error;
  expect(warningActions.data).toHaveLength(1);

  const bodyText = await page.locator('body').innerText();
  expect(bodyText).not.toContain(author.email);
  expect(bodyText).not.toContain(reporter.email);
});
