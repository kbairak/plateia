BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SET local search_path = extensions, public;
SELECT
  no_plan();
DELETE FROM public.moderation_emails;
DELETE FROM public.moderation_actions;
DELETE FROM public.account_restrictions;
DELETE FROM public.report_cycles;
DELETE FROM public.moderation_allowlist;
-- Fixture users: moderator, author/sender, three reporters.
INSERT INTO auth.users(id, instance_id, aud, role, email, created_at, updated_at)
VALUES
  ('f9100000-0000-4000-8000-000000000001', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'mail-mod@example.com', now(), now()),
('f9100000-0000-4000-8000-000000000002', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'mail-author@example.com', now(), now()),
('f9100000-0000-4000-8000-000000000003', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'mail-reporter1@example.com', now(), now()),
('f9100000-0000-4000-8000-000000000004', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'mail-reporter2@example.com', now(), now()),
('f9100000-0000-4000-8000-000000000005', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'mail-reporter3@example.com', now(), now());
INSERT INTO public.profiles(id, handle, languages)
VALUES
  ('f9100000-0000-4000-8000-000000000001', 'mail-mod', ARRAY['en']),
('f9100000-0000-4000-8000-000000000002', 'mail-author', ARRAY['en']),
('f9100000-0000-4000-8000-000000000003', 'mail-reporter1', ARRAY['en']),
('f9100000-0000-4000-8000-000000000004', 'mail-reporter2', ARRAY['en']),
('f9100000-0000-4000-8000-000000000005', 'mail-reporter3', ARRAY['en']);
INSERT INTO public.posts(id, author_id, text, lang, nsfw, is_remote, status, expires_at, created_at)
VALUES
  ('e9100000-0000-4000-8000-000000000001', 'f9100000-0000-4000-8000-000000000002', 'Reported post body for email tests', 'en', FALSE, TRUE, 'open', now() + INTERVAL '5 days', now() - INTERVAL '5 days'),
('e9100000-0000-4000-8000-000000000002', 'f9100000-0000-4000-8000-000000000002', 'Reported post body for actioned email', 'en', FALSE, TRUE, 'open', now() + INTERVAL '5 days', now() - INTERVAL '3 days'),
('e9100000-0000-4000-8000-000000000003', 'f9100000-0000-4000-8000-000000000002', 'Reported post body for resolved warning', 'en', FALSE, TRUE, 'open', now() + INTERVAL '5 days', now() - INTERVAL '2 days'),
('e9100000-0000-4000-8000-000000000004', 'f9100000-0000-4000-8000-000000000002', 'Reported post body for reporter deletion', 'en', FALSE, TRUE, 'open', now() + INTERVAL '5 days', now() - INTERVAL '1 day');
INSERT INTO public.threads(id, kind, created_by, direct_key, created_at)
  VALUES ('b9100000-0000-4000-8000-000000000001', 'direct', 'f9100000-0000-4000-8000-000000000002', 'f9100000-0000-4000-8000-000000000002:f9100000-0000-4000-8000-000000000003', now() - INTERVAL '4 days');
INSERT INTO public.thread_participants(thread_id, user_id, role)
VALUES
  ('b9100000-0000-4000-8000-000000000001', 'f9100000-0000-4000-8000-000000000002', 'member'),
('b9100000-0000-4000-8000-000000000001', 'f9100000-0000-4000-8000-000000000003', 'member');
INSERT INTO public.messages(id, thread_id, sender_id, body, created_at)
  VALUES ('a9100000-0000-4000-8000-000000000001', 'b9100000-0000-4000-8000-000000000001', 'f9100000-0000-4000-8000-000000000002', 'Reported message body for email tests', now() - INTERVAL '4 days');
INSERT INTO public.report_cycles(id, post_id, message_id, opened_at, closed_at, resolution)
VALUES
  ('c9100000-0000-4000-8000-000000000001', 'e9100000-0000-4000-8000-000000000001', NULL, now() - INTERVAL '5 days', NULL, NULL),
('c9100000-0000-4000-8000-000000000002', NULL, 'a9100000-0000-4000-8000-000000000001', now() - INTERVAL '4 days', NULL, NULL),
('c9100000-0000-4000-8000-000000000003', 'e9100000-0000-4000-8000-000000000002', NULL, now() - INTERVAL '3 days', NULL, NULL),
('c9100000-0000-4000-8000-000000000004', 'e9100000-0000-4000-8000-000000000003', NULL, now() - INTERVAL '2 days', now() - INTERVAL '1 day', 'actioned'),
('c9100000-0000-4000-8000-000000000005', 'e9100000-0000-4000-8000-000000000004', NULL, now() - INTERVAL '1 day', NULL, NULL);
INSERT INTO public.reports(cycle_id, reporter_id, reason_code, details)
VALUES
  ('c9100000-0000-4000-8000-000000000001', 'f9100000-0000-4000-8000-000000000003', 'spam', 'one'),
('c9100000-0000-4000-8000-000000000001', 'f9100000-0000-4000-8000-000000000004', 'spam', 'two'),
('c9100000-0000-4000-8000-000000000002', 'f9100000-0000-4000-8000-000000000003', 'harassment', 'message'),
('c9100000-0000-4000-8000-000000000003', 'f9100000-0000-4000-8000-000000000003', 'hate', 'actioned'),
('c9100000-0000-4000-8000-000000000004', 'f9100000-0000-4000-8000-000000000003', 'other', 'resolved'),
('c9100000-0000-4000-8000-000000000005', 'f9100000-0000-4000-8000-000000000005', 'spam', 'deleting reporter');
INSERT INTO public.moderation_allowlist(user_id)
  VALUES ('f9100000-0000-4000-8000-000000000001');
-- Privileges and authorization.
SELECT
  is(has_table_privilege('authenticated', 'public.moderation_emails', 'SELECT'),
    FALSE,
    'authenticated cannot read email outbox');
SELECT
  is(has_function_privilege('anon', 'public.moderator_warn_user(uuid)', 'EXECUTE'),
    FALSE,
    'anon cannot warn');
SELECT
  is(has_function_privilege('authenticated', 'public.moderator_warn_user(uuid)', 'EXECUTE'),
    TRUE,
    'authenticated can warn');
SELECT
  is(has_function_privilege('anon', 'public.moderator_retry_email(uuid)', 'EXECUTE'),
    FALSE,
    'anon cannot retry email');
SELECT
  is(has_function_privilege('authenticated', 'public.moderator_retry_email(uuid)', 'EXECUTE'),
    TRUE,
    'authenticated can retry email');
SELECT
  is(has_function_privilege('anon', 'public.claim_moderation_email_batch(integer)', 'EXECUTE'),
    FALSE,
    'anon cannot claim email batch');
SELECT
  is(has_function_privilege('authenticated', 'public.claim_moderation_email_batch(integer)', 'EXECUTE'),
    FALSE,
    'authenticated cannot claim email batch');
SELECT
  is(has_function_privilege('service_role', 'public.claim_moderation_email_batch(integer)', 'EXECUTE'),
    TRUE,
    'service role can claim email batch');
SELECT
  is(has_function_privilege('authenticated', 'public._insert_moderation_email(uuid,uuid,uuid,text,text,text,timestamptz)', 'EXECUTE'),
    FALSE,
    'authenticated cannot insert emails directly');
SELECT
  set_config('request.jwt.claims', '', TRUE);
SELECT
  throws_ok($$ SELECT public.moderator_warn_user('c9100000-0000-4000-8000-000000000001') $$, '28000', 'not_authenticated', 'unauthenticated warn rejected');
SELECT
  set_config('request.jwt.claims', '{"sub":"f9100000-0000-4000-8000-000000000003"}', TRUE);
SELECT
  throws_ok($$ SELECT public.moderator_warn_user('c9100000-0000-4000-8000-000000000001') $$, 'P0001', 'moderator_access_denied', 'non-moderator warn denied');
SELECT
  set_config('request.jwt.claims', '{"sub":"f9100000-0000-4000-8000-000000000001"}', TRUE);
SELECT
  throws_ok($$ SELECT public.moderator_warn_user('c9100000-0000-4000-8000-000000000099') $$, 'P0001', 'report_cycle_unavailable', 'unknown warning cycle rejected');
-- Default flags create no email. Restore never emails.
SELECT
  lives_ok($$ SELECT public.moderator_set_post_hidden('e9100000-0000-4000-8000-000000000001', TRUE) $$, 'default hide succeeds');
SELECT
  is((
      SELECT
        count(*)::int
      FROM
        public.moderation_emails),
      0,
      'default hide creates no email');
SELECT
  lives_ok($$ SELECT public.moderator_set_post_hidden('e9100000-0000-4000-8000-000000000001', FALSE) $$, 'default restore succeeds');
SELECT
  is((
      SELECT
        count(*)::int
      FROM
        public.moderation_emails),
      0,
      'default restore creates no email');
-- Hide post email.
SELECT
  lives_ok($$ SELECT public.moderator_set_post_hidden('e9100000-0000-4000-8000-000000000001', TRUE, TRUE) $$, 'hide post with email succeeds');
SELECT
  ok((
      SELECT
        count(*) = 1
        AND bool_and(me.cycle_id = 'c9100000-0000-4000-8000-000000000001'
          AND me.recipient_user_id = 'f9100000-0000-4000-8000-000000000002'
          AND me.kind = 'author_action'
          AND me.template_key = 'post_hidden'
          AND me.status = 'queued'
          AND me.attempts = 0
          AND me.subject = 'Your Plateia post was removed'
          AND me.text_body LIKE '%Reported post body for email tests%'
          AND ma.action_type = 'hide_post'
          AND ma.post_id = 'e9100000-0000-4000-8000-000000000001')
      FROM
        public.moderation_emails me
        JOIN public.moderation_actions ma ON ma.id = me.moderation_action_id),
      'post hide email links action, cycle, recipient, and excerpt');
SELECT
  lives_ok($$ SELECT public.moderator_set_post_hidden('e9100000-0000-4000-8000-000000000001', FALSE, TRUE) $$, 'restore with email flag succeeds');
SELECT
  is((
      SELECT
        count(*)::int
      FROM
        public.moderation_emails),
      1,
      'restore never creates email');
-- Hide message email.
SELECT
  lives_ok($$ SELECT public.moderator_set_message_hidden('a9100000-0000-4000-8000-000000000001', TRUE, TRUE) $$, 'hide message with email succeeds');
SELECT
  ok((
      SELECT
        count(*) = 1
        AND bool_and(me.cycle_id = 'c9100000-0000-4000-8000-000000000002'
          AND me.recipient_user_id = 'f9100000-0000-4000-8000-000000000002'
          AND me.kind = 'author_action'
          AND me.template_key = 'message_hidden'
          AND me.subject = 'Your Plateia message was removed'
          AND me.text_body LIKE '%Reported message body for email tests%'
          AND ma.action_type = 'hide_message'
          AND ma.message_id = 'a9100000-0000-4000-8000-000000000001')
      FROM
        public.moderation_emails me
        JOIN public.moderation_actions ma ON ma.id = me.moderation_action_id
      WHERE
        me.template_key = 'message_hidden'), 'message hide email links action, cycle, sender, and excerpt');
SELECT
  lives_ok($$ SELECT public.moderator_set_message_hidden('a9100000-0000-4000-8000-000000000001', FALSE, TRUE) $$, 'message restore with email flag succeeds');
SELECT
  is((
      SELECT
        count(*)::int
      FROM
        public.moderation_emails),
      2,
      'message restore never creates email');
-- Account emails.
SELECT
  lives_ok($$ SELECT public.moderator_suspend_user('f9100000-0000-4000-8000-000000000002', 7, TRUE) $$, 'suspend with email succeeds');
SELECT
  ok((
      SELECT
        count(*) = 1
        AND bool_and(me.kind = 'author_action'
          AND me.template_key = 'account_suspended'
          AND me.recipient_user_id = 'f9100000-0000-4000-8000-000000000002'
          AND me.subject = 'Your Plateia account has been suspended'
          AND me.text_body = format('Your Plateia account has been suspended until %s. During this time you cannot use the app.', to_char(ar.suspended_until AT TIME ZONE 'UTC', 'YYYY-MM-DD HH24:MI:SS "UTC"'))
          AND me.cycle_id = 'c9100000-0000-4000-8000-000000000005')
      FROM
        public.moderation_emails me
        JOIN public.account_restrictions ar ON ar.user_id = me.recipient_user_id
      WHERE
        me.template_key = 'account_suspended'), 'suspension email has exact UTC expiry and linked cycle');
SELECT
  lives_ok($$ SELECT public.moderator_lift_suspension('f9100000-0000-4000-8000-000000000002') $$, 'lift suspension succeeds');
SELECT
  is((
      SELECT
        count(*)::int
      FROM
        public.moderation_emails),
      3,
      'lift suspension never creates email');
SELECT
  lives_ok($$ SELECT public.moderator_ban_user('f9100000-0000-4000-8000-000000000002', TRUE) $$, 'ban with email succeeds');
SELECT
  ok((
      SELECT
        count(*) = 1
        AND bool_and(me.kind = 'author_action'
          AND me.template_key = 'account_banned'
          AND me.recipient_user_id = 'f9100000-0000-4000-8000-000000000002'
          AND me.text_body LIKE '%banned indefinitely%'
          AND me.status = 'queued')
      FROM
        public.moderation_emails me
      WHERE
        me.template_key = 'account_banned'), 'ban email states indefinite restriction while target can still receive mail');
SELECT
  lives_ok($$ SELECT public.moderator_unban_user('f9100000-0000-4000-8000-000000000002') $$, 'unban succeeds');
SELECT
  is((
      SELECT
        count(*)::int
      FROM
        public.moderation_emails),
      4,
      'unban never creates email');
-- Reporter outcome emails.
SELECT
  lives_ok($$ SELECT public.moderator_resolve_report_cycle('c9100000-0000-4000-8000-000000000001', 'dismissed', TRUE) $$, 'dismiss with reporter email succeeds');
SELECT
  ok((
      SELECT
        count(*) = 2
        AND count(DISTINCT me.recipient_user_id) = 2
        AND bool_and(me.kind = 'reporter_outcome'
          AND me.template_key = 'cycle_dismissed'
          AND me.status = 'queued'
          AND me.text_body LIKE '%dismissed%'
          AND me.text_body LIKE '%post%'
          AND ma.action_type = 'resolve_cycle'
          AND ma.resolution = 'dismissed')
      FROM
        public.moderation_emails me
        JOIN public.moderation_actions ma ON ma.id = me.moderation_action_id
      WHERE
        me.cycle_id = 'c9100000-0000-4000-8000-000000000001'
        AND me.kind = 'reporter_outcome'),
      'dismiss creates one outcome email per distinct reporter linked to resolve action');
SELECT
  lives_ok($$ SELECT public.moderator_resolve_report_cycle('c9100000-0000-4000-8000-000000000002', 'actioned') $$, 'default resolve flag succeeds');
SELECT
  is((
      SELECT
        count(*)::int
      FROM
        public.moderation_emails),
      6,
      'default resolve creates no reporter emails');
SELECT
  lives_ok($$ SELECT public.moderator_resolve_report_cycle('c9100000-0000-4000-8000-000000000003', 'actioned', TRUE) $$, 'actioned with reporter email succeeds');
SELECT
  ok((
      SELECT
        count(*) = 1
        AND bool_and(me.kind = 'reporter_outcome'
          AND me.template_key = 'cycle_actioned'
          AND me.recipient_user_id = 'f9100000-0000-4000-8000-000000000003'
          AND me.text_body LIKE '%took action%'
          AND me.text_body LIKE '%post%')
      FROM
        public.moderation_emails me
      WHERE
        me.cycle_id = 'c9100000-0000-4000-8000-000000000003'), 'actioned email reports exact outcome without enforcement details');
-- Standalone warnings.
SELECT
  lives_ok($$ SELECT public.moderator_warn_user('c9100000-0000-4000-8000-000000000002') $$, 'warn allowed on resolved cycle');
SELECT
  ok((
      SELECT
        count(*) = 1
        AND bool_and(action_type = 'warn_user'
          AND cycle_id = 'c9100000-0000-4000-8000-000000000002'
          AND target_user_id = 'f9100000-0000-4000-8000-000000000002'
          AND post_id IS NULL
          AND message_id IS NULL
          AND resolution IS NULL
          AND resulting_state ->> 'warning' = 'requested')
      FROM
        public.moderation_actions
      WHERE
        action_type = 'warn_user'), 'warning creates linked audit action');
SELECT
  ok((
      SELECT
        count(*) = 1
        AND bool_and(me.kind = 'warning'
          AND me.template_key = 'user_warning'
          AND me.recipient_user_id = 'f9100000-0000-4000-8000-000000000002'
          AND me.cycle_id = 'c9100000-0000-4000-8000-000000000002'
          AND me.text_body LIKE '%community rules%'
          AND me.text_body LIKE '%Reported message body for email tests%'
          AND me.moderation_action_id =(
            SELECT
              id
            FROM public.moderation_actions
            WHERE
              action_type = 'warn_user'))
      FROM
        public.moderation_emails me
      WHERE
        me.kind = 'warning'), 'warning email links action, resolved cycle, target, and excerpt');
SELECT
  throws_ok($$ SELECT public.moderator_warn_user('c9100000-0000-4000-8000-000000000002') $$, 'P0001', 'warning_already_issued', 'duplicate warning rejected');
SELECT
  ok((
      SELECT
        (
          SELECT
            count(*)
          FROM
            public.moderation_actions
          WHERE
            action_type = 'warn_user') = 1
          AND (
            SELECT
              count(*)
            FROM
              public.moderation_emails
            WHERE
              kind = 'warning') = 1), 'duplicate warning adds no action or email');
-- Retry behavior.
SELECT
  throws_ok($$
    SELECT
      public.moderator_retry_email((
        SELECT
          id
        FROM public.moderation_emails
        WHERE
          cycle_id = 'c9100000-0000-4000-8000-000000000002'
          AND kind = 'warning')) $$, 'P0001', 'email_not_retryable', 'queued email cannot retry');
UPDATE
  public.moderation_emails
SET
  status = 'failed',
  last_error = 'provider_timeout',
  sending_at = now(),
  attempts = 2,
  idempotency_key = 'fixed-warning-key'
WHERE
  cycle_id = 'c9100000-0000-4000-8000-000000000002'
  AND kind = 'warning';
SELECT
  lives_ok($$
    SELECT
      public.moderator_retry_email((
        SELECT
          id
        FROM public.moderation_emails
        WHERE
          cycle_id = 'c9100000-0000-4000-8000-000000000002'
          AND kind = 'warning')) $$, 'failed email retry succeeds');
SELECT
  ok((
      SELECT
        status = 'queued'
        AND last_error IS NULL
        AND sending_at IS NULL
        AND attempts = 2
        AND idempotency_key = 'fixed-warning-key'
        AND subject = 'Community rules warning from Plateia'
        AND text_body LIKE '%Reported message body for email tests%'
      FROM
        public.moderation_emails
      WHERE
        cycle_id = 'c9100000-0000-4000-8000-000000000002'
        AND kind = 'warning'),
      'retry requeues same row without incrementing attempts or changing content/key');
SELECT
  throws_ok($$ SELECT public.moderator_retry_email('00000000-0000-0000-0000-000000000099') $$, 'P0001', 'email_unavailable', 'unknown email retry rejected');
-- Recipient deletion cancels and scrubs.
SELECT
  lives_ok($$ SELECT public.moderator_resolve_report_cycle('c9100000-0000-4000-8000-000000000005', 'dismissed', TRUE) $$, 'resolve cycle with soon-deleted reporter succeeds');
SELECT
  ok((
      SELECT
        count(*) = 1
        AND min(status) = 'queued'
      FROM
        public.moderation_emails
      WHERE
        cycle_id = 'c9100000-0000-4000-8000-000000000005'
        AND recipient_user_id = 'f9100000-0000-4000-8000-000000000005'),
      'reporter email queued before recipient deletion');
DELETE FROM auth.users
WHERE id = 'f9100000-0000-4000-8000-000000000005';
SELECT
  ok((
      SELECT
        count(*) = 1
        AND bool_and(status = 'cancelled'
          AND last_error = 'recipient_deleted'
          AND subject IS NULL
          AND text_body IS NULL
          AND idempotency_key <> '')
      FROM
        public.moderation_emails
      WHERE
        cycle_id = 'c9100000-0000-4000-8000-000000000005'
        AND recipient_user_id = 'f9100000-0000-4000-8000-000000000005'),
      'recipient deletion cancels and scrubs retained email');
SELECT
  throws_ok($$
    SELECT
      public.moderator_retry_email((
        SELECT
          id
        FROM public.moderation_emails
        WHERE
          cycle_id = 'c9100000-0000-4000-8000-000000000005'
          AND recipient_user_id = 'f9100000-0000-4000-8000-000000000005')) $$, 'P0001', 'email_not_retryable', 'cancelled email cannot retry');
-- Cycle deletion scrubs all rows and cancels unsent ones.
SELECT
  lives_ok($$ SELECT public.moderator_warn_user('c9100000-0000-4000-8000-000000000004') $$, 'warn on resolved closed cycle succeeds');
UPDATE
  public.moderation_emails
SET
  status = 'accepted',
  provider_message_id = 'provider-accepted',
  accepted_at = now()
WHERE
  cycle_id = 'c9100000-0000-4000-8000-000000000004';
DELETE FROM public.report_cycles
WHERE id IN ('c9100000-0000-4000-8000-000000000002', 'c9100000-0000-4000-8000-000000000004');
SELECT
  ok((
      SELECT
        count(*) = 2
        AND bool_and(status = 'cancelled'
          AND last_error = 'cycle_deleted'
          AND subject IS NULL
          AND text_body IS NULL)
      FROM
        public.moderation_emails
      WHERE
        cycle_id = 'c9100000-0000-4000-8000-000000000002'), 'cycle deletion cancels unsent email and scrubs content');
SELECT
  ok((
      SELECT
        count(*) = 1
        AND bool_and(status = 'accepted'
          AND provider_message_id = 'provider-accepted'
          AND subject IS NULL
          AND text_body IS NULL)
      FROM
        public.moderation_emails
      WHERE
        cycle_id = 'c9100000-0000-4000-8000-000000000004'), 'cycle deletion preserves accepted status while scrubbing content');
-- Worker claim, status transitions, and stale lease recovery.
CREATE TEMP TABLE claimed_emails AS
SELECT
  *
FROM
  public.claim_moderation_email_batch(50);
SELECT
  ok((
      SELECT
        count(*) = 6
        AND bool_and(status = 'sending'
          AND attempts = 1
          AND recipient_email LIKE '%@example.com'
          AND cycle_exists)
      FROM
        claimed_emails),
      'worker claims queued batch with recipients, leases, and incremented attempts');
SELECT
  lives_ok(format($$ SELECT public.moderation_email_mark_accepted(%L, 'provider-msg-1') $$,(
        SELECT
          id
        FROM claimed_emails ORDER BY id LIMIT 1)), 'mark accepted succeeds for sending row');
SELECT
  ok((
      SELECT
        status = 'accepted'
        AND provider_message_id = 'provider-msg-1'
        AND accepted_at IS NOT NULL
        AND sending_at IS NULL
        AND last_error IS NULL
      FROM
        public.moderation_emails
      WHERE
        id =(
          SELECT
            id
          FROM
            claimed_emails
          ORDER BY
            id
          LIMIT 1)),
      'accepted transition stores provider id and clears lease/error');
SELECT
  throws_ok(format($$ SELECT public.moderation_email_mark_accepted(%L, 'again') $$,(
        SELECT
          id
        FROM claimed_emails ORDER BY id LIMIT 1)), 'P0001', 'email_not_sending', 'accepted row cannot transition again');
SELECT
  lives_ok(format($$ SELECT public.moderation_email_mark_failed(%L, 'provider_500') $$,(
        SELECT
          id
        FROM claimed_emails ORDER BY id OFFSET 1 LIMIT 1)), 'mark failed succeeds for sending row');
SELECT
  ok((
      SELECT
        status = 'failed'
        AND last_error = 'provider_500'
        AND sending_at IS NULL
      FROM
        public.moderation_emails
      WHERE
        id =(
          SELECT
            id
          FROM
            claimed_emails
          ORDER BY
            id OFFSET 1
          LIMIT 1)),
      'failed transition stores sanitized error and clears lease');
SELECT
  lives_ok(format($$ SELECT public.moderation_email_cancel(%L, 'recipient_deleted') $$,(
        SELECT
          id
        FROM claimed_emails ORDER BY id OFFSET 2 LIMIT 1)), 'service cancel succeeds for sending row');
SELECT
  ok((
      SELECT
        status = 'cancelled'
        AND last_error = 'recipient_deleted'
        AND subject IS NULL
        AND text_body IS NULL
      FROM
        public.moderation_emails
      WHERE
        id =(
          SELECT
            id
          FROM
            claimed_emails
          ORDER BY
            id OFFSET 2
          LIMIT 1)),
      'service cancel scrubs content and marks cancelled');
UPDATE
  public.moderation_emails
SET
  sending_at = now() - INTERVAL '6 minutes'
WHERE
  id =(
    SELECT
      id
    FROM
      claimed_emails
    ORDER BY
      id OFFSET 3
    LIMIT 1);
SELECT
  is((
      SELECT
        count(*)::int
      FROM
        public.claim_moderation_email_batch(1)),
      0,
      'no queued rows remain to claim');
SELECT
  ok((
      SELECT
        status = 'failed'
        AND last_error = 'worker_lease_expired'
        AND sending_at IS NULL
      FROM
        public.moderation_emails
      WHERE
        id =(
          SELECT
            id
          FROM
            claimed_emails
          ORDER BY
            id OFFSET 3
          LIMIT 1)),
      'stale sending lease becomes retryable failed state');
SELECT
  *
FROM
  finish();
ROLLBACK;
