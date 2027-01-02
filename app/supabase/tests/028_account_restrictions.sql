BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SET local search_path = extensions, public;
SELECT
  plan(42);
DELETE FROM public.moderation_actions;
DELETE FROM public.account_restrictions;
DELETE FROM public.report_cycles;
DELETE FROM public.moderation_allowlist;
-- Fixture users: moderator, post author target, message sender target, unlinked user,
-- allowlisted moderator target, reporter.
INSERT INTO auth.users(id, instance_id, aud, role, email, created_at, updated_at)
VALUES
  ('f7000000-0000-4000-8000-000000000001', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'acct-mod@example.com', now(), now()),
('f7000000-0000-4000-8000-000000000002', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'acct-target@example.com', now(), now()),
('f7000000-0000-4000-8000-000000000003', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'acct-target2@example.com', now(), now()),
('f7000000-0000-4000-8000-000000000004', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'acct-unlinked@example.com', now(), now()),
('f7000000-0000-4000-8000-000000000005', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'acct-modtarget@example.com', now(), now()),
('f7000000-0000-4000-8000-000000000006', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'acct-reporter@example.com', now(), now());
INSERT INTO public.profiles(id, handle, languages)
VALUES
  ('f7000000-0000-4000-8000-000000000001', 'acct-mod', ARRAY['en']),
('f7000000-0000-4000-8000-000000000002', 'acct-target', ARRAY['en']),
('f7000000-0000-4000-8000-000000000003', 'acct-target2', ARRAY['en']),
('f7000000-0000-4000-8000-000000000004', 'acct-unlinked', ARRAY['en']),
('f7000000-0000-4000-8000-000000000005', 'acct-modtarget', ARRAY['en']),
('f7000000-0000-4000-8000-000000000006', 'acct-reporter', ARRAY['en']);
INSERT INTO public.posts(id, author_id, text, lang, nsfw, is_remote, status, expires_at, created_at)
  VALUES ('e7000000-0000-4000-8000-000000000001', 'f7000000-0000-4000-8000-000000000002', 'Reported post by target', 'en', FALSE, TRUE, 'open', now() + INTERVAL '5 days', now() - INTERVAL '1 day');
INSERT INTO public.threads(id, kind, created_by, direct_key, created_at)
  VALUES ('b7000000-0000-4000-8000-000000000001', 'direct', 'f7000000-0000-4000-8000-000000000003', 'f7000000-0000-4000-8000-000000000003:f7000000-0000-4000-8000-000000000006', now() - INTERVAL '1 day');
INSERT INTO public.thread_participants(thread_id, user_id, role)
VALUES
  ('b7000000-0000-4000-8000-000000000001', 'f7000000-0000-4000-8000-000000000003', 'member'),
('b7000000-0000-4000-8000-000000000001', 'f7000000-0000-4000-8000-000000000006', 'member');
INSERT INTO public.messages(id, thread_id, sender_id, body, created_at)
  VALUES ('a7000000-0000-4000-8000-000000000001', 'b7000000-0000-4000-8000-000000000001', 'f7000000-0000-4000-8000-000000000003', 'Reported message by target2', now() - INTERVAL '1 hour');
INSERT INTO public.report_cycles(id, post_id, message_id, opened_at, closed_at, resolution)
VALUES
  ('c7000000-0000-4000-8000-000000000001', 'e7000000-0000-4000-8000-000000000001', NULL, now() - INTERVAL '2 days', NULL, NULL),
('c7000000-0000-4000-8000-000000000002', NULL, 'a7000000-0000-4000-8000-000000000001', now() - INTERVAL '1 day', now() - INTERVAL '12 hours', 'dismissed');
INSERT INTO public.reports(cycle_id, reporter_id, reason_code, details)
VALUES
  ('c7000000-0000-4000-8000-000000000001', 'f7000000-0000-4000-8000-000000000006', 'spam', 'post report'),
('c7000000-0000-4000-8000-000000000002', 'f7000000-0000-4000-8000-000000000006', 'harassment', 'message report');
INSERT INTO public.moderation_allowlist(user_id)
VALUES
  ('f7000000-0000-4000-8000-000000000001'),
('f7000000-0000-4000-8000-000000000005');
-- Privileges and auth/target guards.
SELECT
  is(has_table_privilege('authenticated', 'public.account_restrictions', 'SELECT'),
    FALSE,
    'authenticated cannot read account_restrictions');
SELECT
  is(has_function_privilege('anon', 'public.moderator_suspend_user(uuid,integer,boolean)', 'EXECUTE'),
    FALSE,
    'anon cannot execute suspend RPC');
SELECT
  is(has_function_privilege('authenticated', 'public.moderator_suspend_user(uuid,integer,boolean)', 'EXECUTE'),
    TRUE,
    'authenticated can execute suspend RPC');
SELECT
  is(has_function_privilege('authenticated', 'public.get_my_account_standing()', 'EXECUTE'),
    TRUE,
    'authenticated can read own standing');
SELECT
  set_config('request.jwt.claims', '', TRUE);
SELECT
  throws_ok($$ SELECT public.moderator_suspend_user('f7000000-0000-4000-8000-000000000002', 7) $$, '28000', 'not_authenticated', 'unauthenticated suspend rejected');
SELECT
  set_config('request.jwt.claims', '{"sub":"f7000000-0000-4000-8000-000000000006"}', TRUE);
SELECT
  throws_ok($$ SELECT public.moderator_suspend_user('f7000000-0000-4000-8000-000000000002', 7) $$, 'P0001', 'moderator_access_denied', 'non-moderator suspend denied');
SELECT
  set_config('request.jwt.claims', '{"sub":"f7000000-0000-4000-8000-000000000001"}', TRUE);
SELECT
  throws_ok($$ SELECT public.moderator_suspend_user('f7000000-0000-4000-8000-000000000001', 7) $$, 'P0001', 'cannot_restrict_self', 'moderator cannot restrict self');
SELECT
  throws_ok($$ SELECT public.moderator_suspend_user('f7000000-0000-4000-8000-000000000005', 7) $$, 'P0001', 'moderator_target_forbidden', 'moderator cannot restrict another allowlisted moderator');
SELECT
  throws_ok($$ SELECT public.moderator_suspend_user('f7000000-0000-4000-8000-000000000004', 7) $$, 'P0001', 'user_not_report_linked', 'unlinked user cannot be restricted');
SELECT
  throws_ok($$ SELECT public.moderator_suspend_user('f7000000-0000-4000-8000-000000000099', 7) $$, 'P0001', 'user_unavailable', 'unknown user rejected');
SELECT
  throws_ok($$ SELECT public.moderator_suspend_user('f7000000-0000-4000-8000-000000000002', 0) $$, '22023', 'invalid_suspension_days', 'zero suspension days rejected');
SELECT
  throws_ok($$ SELECT public.moderator_suspend_user('f7000000-0000-4000-8000-000000000002', 31) $$, '22023', 'invalid_suspension_days', 'over-30 suspension days rejected');
SELECT
  throws_ok($$ SELECT public.moderator_suspend_user('f7000000-0000-4000-8000-000000000002', NULL) $$, '22023', 'invalid_suspension_days', 'null suspension days rejected');
-- Restrict a currently restricted moderator: account_restricted wins.
INSERT INTO public.account_restrictions(user_id, kind, suspended_until, updated_by)
  VALUES ('f7000000-0000-4000-8000-000000000005', 'suspended', now() + INTERVAL '1 day', 'f7000000-0000-4000-8000-000000000001');
SELECT
  set_config('request.jwt.claims', '{"sub":"f7000000-0000-4000-8000-000000000005"}', TRUE);
SELECT
  throws_ok($$ SELECT public.moderator_suspend_user('f7000000-0000-4000-8000-000000000002', 7) $$, 'P0001', 'account_restricted', 'restricted moderator cannot act');
DELETE FROM public.account_restrictions
WHERE user_id = 'f7000000-0000-4000-8000-000000000005';
-- Suspend, replace suspension, ban, unban, lift.
SELECT
  set_config('request.jwt.claims', '{"sub":"f7000000-0000-4000-8000-000000000001"}', TRUE);
SELECT
  lives_ok($$ SELECT public.moderator_suspend_user('f7000000-0000-4000-8000-000000000002', 7) $$, 'report-linked post author suspended');
SELECT
  ok((
      SELECT
        kind = 'suspended'
        AND ABS(EXTRACT(EPOCH FROM (suspended_until -(now() + INTERVAL '7 days')))) < 5
        AND updated_by = 'f7000000-0000-4000-8000-000000000001'
      FROM
        public.account_restrictions
      WHERE
        user_id = 'f7000000-0000-4000-8000-000000000002'), 'suspension row stores 7-day expiry and actor');
SELECT
  ok((
      SELECT
        count(*) = 1
        AND bool_and(action_type = 'suspend_user'
          AND actor_id = 'f7000000-0000-4000-8000-000000000001'
          AND target_user_id = 'f7000000-0000-4000-8000-000000000002'
          AND cycle_id IS NULL
          AND post_id IS NULL
          AND message_id IS NULL
          AND resulting_state ->> 'standing' = 'suspended'
          AND resulting_state ? 'suspended_until')
      FROM
        public.moderation_actions),
      'suspend audit recorded atomically');
SELECT
  set_config('request.jwt.claims', '{"sub":"f7000000-0000-4000-8000-000000000002"}', TRUE);
SELECT
  ok((
      SELECT
        standing = 'suspended'
        AND suspended_until IS NOT NULL
      FROM
        public.get_my_account_standing()),
      'restricted user reads own suspension standing');
SELECT
  set_config('request.jwt.claims', '{"sub":"f7000000-0000-4000-8000-000000000001"}', TRUE);
SELECT
  lives_ok($$ SELECT public.moderator_suspend_user('f7000000-0000-4000-8000-000000000002', 30) $$, 'replacing existing suspension succeeds');
SELECT
  ok((
      SELECT
        ABS(EXTRACT(EPOCH FROM (suspended_until -(now() + INTERVAL '30 days')))) < 5
      FROM
        public.account_restrictions
      WHERE
        user_id = 'f7000000-0000-4000-8000-000000000002'), 'replacement suspension resets expiry from now');
SELECT
  lives_ok($$ SELECT public.moderator_ban_user('f7000000-0000-4000-8000-000000000002') $$, 'suspend can be replaced by ban');
SELECT
  ok((
      SELECT
        kind = 'banned'
        AND suspended_until IS NULL
      FROM
        public.account_restrictions
      WHERE
        user_id = 'f7000000-0000-4000-8000-000000000002'), 'ban clears suspension expiry');
SELECT
  throws_ok($$ SELECT public.moderator_suspend_user('f7000000-0000-4000-8000-000000000002', 7) $$, 'P0001', 'user_is_banned', 'banned user cannot be suspended');
SELECT
  throws_ok($$ SELECT public.moderator_ban_user('f7000000-0000-4000-8000-000000000002') $$, 'P0001', 'user_already_banned', 'duplicate ban rejected');
SELECT
  set_config('request.jwt.claims', '{"sub":"f7000000-0000-4000-8000-000000000002"}', TRUE);
SELECT
  ok((
      SELECT
        standing = 'banned'
        AND suspended_until IS NULL
      FROM
        public.get_my_account_standing()),
      'banned user reads own banned standing without expiry');
SELECT
  set_config('request.jwt.claims', '{"sub":"f7000000-0000-4000-8000-000000000001"}', TRUE);
SELECT
  lives_ok($$ SELECT public.moderator_unban_user('f7000000-0000-4000-8000-000000000002') $$, 'banned user unbanned');
SELECT
  ok(NOT EXISTS (
      SELECT
        1
      FROM
        public.account_restrictions
      WHERE
        user_id = 'f7000000-0000-4000-8000-000000000002'), 'unban removes standing record');
SELECT
  set_config('request.jwt.claims', '{"sub":"f7000000-0000-4000-8000-000000000002"}', TRUE);
SELECT
  ok((
      SELECT
        standing = 'active'
        AND suspended_until IS NULL
      FROM
        public.get_my_account_standing()),
      'unban returns active and never revives suspension');
SELECT
  set_config('request.jwt.claims', '{"sub":"f7000000-0000-4000-8000-000000000001"}', TRUE);
SELECT
  throws_ok($$ SELECT public.moderator_unban_user('f7000000-0000-4000-8000-000000000002') $$, 'P0001', 'user_not_banned', 'unban active user rejected');
-- Message-sender target linked through resolved/closed historical cycle.
SELECT
  lives_ok($$ SELECT public.moderator_suspend_user('f7000000-0000-4000-8000-000000000003', 1) $$, 'message sender with historical closed cycle suspended');
SELECT
  lives_ok($$ SELECT public.moderator_lift_suspension('f7000000-0000-4000-8000-000000000003') $$, 'active suspension lifted early');
SELECT
  ok(NOT EXISTS (
      SELECT
        1
      FROM
        public.account_restrictions
      WHERE
        user_id = 'f7000000-0000-4000-8000-000000000003'), 'lift removes suspension record');
SELECT
  throws_ok($$ SELECT public.moderator_lift_suspension('f7000000-0000-4000-8000-000000000003') $$, 'P0001', 'user_not_suspended', 'lift active user rejected');
-- Expired suspension reads active and cannot be lifted; ban still replaces it.
INSERT INTO public.account_restrictions(user_id, kind, suspended_until, updated_by)
  VALUES ('f7000000-0000-4000-8000-000000000003', 'suspended', now() - INTERVAL '1 minute', 'f7000000-0000-4000-8000-000000000001');
SELECT
  set_config('request.jwt.claims', '{"sub":"f7000000-0000-4000-8000-000000000003"}', TRUE);
SELECT
  ok((
      SELECT
        standing = 'active'
        AND suspended_until IS NULL
      FROM
        public.get_my_account_standing()),
      'expired suspension evaluates active');
SELECT
  set_config('request.jwt.claims', '{"sub":"f7000000-0000-4000-8000-000000000001"}', TRUE);
SELECT
  throws_ok($$ SELECT public.moderator_lift_suspension('f7000000-0000-4000-8000-000000000003') $$, 'P0001', 'user_not_suspended', 'expired suspension cannot be lifted');
SELECT
  lives_ok($$ SELECT public.moderator_ban_user('f7000000-0000-4000-8000-000000000003') $$, 'expired suspended row can be banned');
SELECT
  ok((
      SELECT
        count(*) = 1
        AND bool_and(action_type = 'ban_user'
          AND target_user_id = 'f7000000-0000-4000-8000-000000000003')
      FROM
        public.moderation_actions
      WHERE
        target_user_id = 'f7000000-0000-4000-8000-000000000003'
        AND action_type = 'ban_user'),
      'ban historical-cycle target audited');
SELECT
  ok(NOT EXISTS (
      SELECT
        1
      FROM
        public.report_cycles
      WHERE
        id = 'c7000000-0000-4000-8000-000000000001'
        AND closed_at IS NOT NULL),
      'restriction does not resolve open cycle');
-- Moderation read payload exposes target standing/expiry.
SELECT
  set_config('request.jwt.claims', '{"sub":"f7000000-0000-4000-8000-000000000001"}', TRUE);
SELECT
  public.moderator_ban_user('f7000000-0000-4000-8000-000000000002');
SELECT
  ok((
      SELECT
        CYCLE ->> 'target_user_id' = 'f7000000-0000-4000-8000-000000000002'
        AND CYCLE ->> 'target_standing' = 'banned'
        AND CYCLE -> 'target_suspended_until' = 'null'::jsonb
      FROM
        public.get_moderation_report_cycles(20, NULL)
      WHERE
        CYCLE ->> 'cycle_id' = 'c7000000-0000-4000-8000-000000000001'), 'moderation payload exposes banned target standing');
-- Target deletion cascades restriction but retains audit target id; moderator deletion nulls actor.
DELETE FROM auth.users
WHERE id = 'f7000000-0000-4000-8000-000000000003';
SELECT
  ok(NOT EXISTS (
      SELECT
        1
      FROM
        public.account_restrictions
      WHERE
        user_id = 'f7000000-0000-4000-8000-000000000003'), 'deleting user cascades restriction row');
SELECT
  ok((
      SELECT
        count(*) >= 3
        AND bool_and(target_user_id = 'f7000000-0000-4000-8000-000000000003')
      FROM
        public.moderation_actions
      WHERE
        target_user_id = 'f7000000-0000-4000-8000-000000000003'), 'deleting user retains audit target id');
DELETE FROM auth.users
WHERE id = 'f7000000-0000-4000-8000-000000000001';
SELECT
  ok((
      SELECT
        count(*) = 3
        AND bool_and(actor_id IS NULL)
      FROM
        public.moderation_actions
      WHERE
        target_user_id = 'f7000000-0000-4000-8000-000000000003'), 'deleting moderator nulls actor on account audits');
SELECT
  *
FROM
  finish();
ROLLBACK;
