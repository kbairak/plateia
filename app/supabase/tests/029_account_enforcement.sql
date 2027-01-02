BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SET local search_path = extensions, public;
SELECT
  plan(33);
DELETE FROM public.moderation_actions;
DELETE FROM public.account_restrictions;
DELETE FROM public.report_cycles;
DELETE FROM public.moderation_allowlist;
-- Fixture users/profiles.
INSERT INTO auth.users(id, instance_id, aud, role, email, created_at, updated_at)
VALUES
  ('f8000000-0000-4000-8000-000000000001', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'restricted@example.com', now(), now()),
('f8000000-0000-4000-8000-000000000002', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'active-other@example.com', now(), now()),
('f8000000-0000-4000-8000-000000000003', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'delete-restricted@example.com', now(), now());
INSERT INTO public.profiles(id, handle, languages)
VALUES
  ('f8000000-0000-4000-8000-000000000001', 'restricted-user', ARRAY['en']),
('f8000000-0000-4000-8000-000000000002', 'active-other', ARRAY['en']),
('f8000000-0000-4000-8000-000000000003', 'delete-restricted', ARRAY['en']);
INSERT INTO public.posts(id, author_id, text, lang, nsfw, is_remote, status, expires_at, created_at)
VALUES
  ('e8000000-0000-4000-8000-000000000001', 'f8000000-0000-4000-8000-000000000001', 'Restricted user post', 'en', FALSE, TRUE, 'open', now() + INTERVAL '5 days', now() - INTERVAL '1 day'),
('e8000000-0000-4000-8000-000000000002', 'f8000000-0000-4000-8000-000000000002', 'Active user post', 'en', FALSE, TRUE, 'open', now() + INTERVAL '5 days', now() - INTERVAL '1 day');
INSERT INTO public.swipes(user_id, post_id, direction)
  VALUES ('f8000000-0000-4000-8000-000000000001', 'e8000000-0000-4000-8000-000000000002', 'interested');
INSERT INTO public.threads(id, kind, created_by, direct_key, created_at)
  VALUES ('b8000000-0000-4000-8000-000000000001', 'direct', 'f8000000-0000-4000-8000-000000000001', 'f8000000-0000-4000-8000-000000000001:f8000000-0000-4000-8000-000000000002', now() - INTERVAL '1 day');
INSERT INTO public.thread_participants(thread_id, user_id, role)
VALUES
  ('b8000000-0000-4000-8000-000000000001', 'f8000000-0000-4000-8000-000000000001', 'member'),
('b8000000-0000-4000-8000-000000000001', 'f8000000-0000-4000-8000-000000000002', 'member');
INSERT INTO public.messages(id, thread_id, sender_id, body, created_at)
  VALUES ('a8000000-0000-4000-8000-000000000001', 'b8000000-0000-4000-8000-000000000001', 'f8000000-0000-4000-8000-000000000002', 'visible active message', now() - INTERVAL '1 hour');
INSERT INTO public.report_cycles(id, post_id, opened_at)
  VALUES ('c8000000-0000-4000-8000-000000000001', 'e8000000-0000-4000-8000-000000000001', now() - INTERVAL '1 day');
INSERT INTO public.reports(cycle_id, reporter_id, reason_code, details)
  VALUES ('c8000000-0000-4000-8000-000000000001', 'f8000000-0000-4000-8000-000000000002', 'spam', 'report');
INSERT INTO public.account_restrictions(user_id, kind, suspended_until, updated_by)
VALUES
  ('f8000000-0000-4000-8000-000000000001', 'suspended', now() + INTERVAL '2 days', 'f8000000-0000-4000-8000-000000000002'),
('f8000000-0000-4000-8000-000000000003', 'banned', NULL, 'f8000000-0000-4000-8000-000000000002');
-- Every normal authenticated RPC carries an active-standing guard.
SELECT
  ok(NOT EXISTS (
      SELECT
        1
      FROM
        pg_proc p
        JOIN pg_namespace n ON n.oid = p.pronamespace
      WHERE
        n.nspname = 'public'
        AND p.prokind = 'f'
        AND has_function_privilege('authenticated', p.oid, 'EXECUTE')
        AND p.proname IN ('add_peer_to_post_group', 'block_user', 'close_post', 'close_thread', 'count_my_interested', 'count_unread_threads', 'create_post', 'delete_push_subscription', 'discard_interested', 'ensure_post_group', 'get_deck', 'get_interested', 'get_moderation_report_cycles', 'get_my_blocks', 'get_my_posts', 'get_my_profile', 'get_my_threads', 'get_post_group_candidates', 'get_thread', 'get_thread_messages', 'leave_group', 'mark_thread_read', 'moderator_resolve_report_cycle', 'moderator_set_message_hidden', 'moderator_set_post_hidden', 'rejoin_group', 'reopen_thread', 'report_message', 'report_post', 'save_push_subscription', 'set_my_locale', 'set_post_nsfw', 'start_chat', 'swipe_post', 'sync_post_group_members', 'unblock_user', 'undo_swipe', 'upsert_my_profile')
        AND position('_assert_account_active' IN p.prosrc) = 0),
      'all normal RPCs contain standing guard');
-- Restricted user behavior and protected helper/read surfaces.
SELECT
  set_config('request.jwt.claims', '{"sub":"f8000000-0000-4000-8000-000000000001"}', TRUE);
SELECT
  ok((
      SELECT
        standing = 'suspended'
        AND suspended_until IS NOT NULL
      FROM
        public.get_my_account_standing()),
      'restricted user can read own standing');
SELECT
  throws_ok($$ SELECT * FROM public.get_my_profile() $$, 'P0001', 'account_restricted', 'restricted cannot read profile RPC');
SELECT
  throws_ok($$ SELECT * FROM public.get_my_posts() $$, 'P0001', 'account_restricted', 'restricted cannot read my posts RPC');
SELECT
  throws_ok($$ SELECT * FROM public.get_deck('all', 'recent', 25, TRUE, NULL, 20, NULL) $$, 'P0001', 'account_restricted', 'restricted cannot read deck RPC');
SELECT
  throws_ok($$ SELECT public.swipe_post('e8000000-0000-4000-8000-000000000002', 'skipped') $$, 'P0001', 'account_restricted', 'restricted cannot swipe');
SELECT
  throws_ok($$ SELECT public.count_my_interested() $$, 'P0001', 'account_restricted', 'restricted cannot count interested');
SELECT
  throws_ok($$ SELECT * FROM public.get_my_threads(20, NULL) $$, 'P0001', 'account_restricted', 'restricted cannot list threads');
SELECT
  throws_ok($$ SELECT * FROM public.get_thread('b8000000-0000-4000-8000-000000000001') $$, 'P0001', 'account_restricted', 'restricted cannot read thread');
SELECT
  throws_ok($$ SELECT * FROM public.get_thread_messages('b8000000-0000-4000-8000-000000000001') $$, 'P0001', 'account_restricted', 'restricted cannot read thread messages');
SELECT
  throws_ok($$ SELECT public.mark_thread_read('b8000000-0000-4000-8000-000000000001') $$, 'P0001', 'account_restricted', 'restricted cannot mark read');
SELECT
  throws_ok($$ SELECT public.report_post('e8000000-0000-4000-8000-000000000002', 'spam', NULL) $$, 'P0001', 'account_restricted', 'restricted cannot report');
SELECT
  throws_ok($$ SELECT public.save_push_subscription('https://push.test/restricted', 'p', 'a', 'web') $$, 'P0001', 'account_restricted', 'restricted cannot save push subscription');
SELECT
  throws_ok($$ SELECT * FROM public.get_moderation_report_cycles(20, NULL) $$, 'P0001', 'account_restricted', 'restricted cannot read moderation inbox');
SELECT
  throws_ok($$ SELECT public.moderator_set_post_hidden('e8000000-0000-4000-8000-000000000001', TRUE) $$, 'P0001', 'account_restricted', 'restricted cannot invoke moderation action');
SELECT
  is(public._can_read_thread('b8000000-0000-4000-8000-000000000001'),
    FALSE,
    'restricted helper cannot read thread');
SELECT
  is(public._can_read_message('b8000000-0000-4000-8000-000000000001', now()),
    FALSE,
    'restricted helper cannot read message');
SELECT
  is(public._can_send_message('b8000000-0000-4000-8000-000000000001'),
    FALSE,
    'restricted helper cannot send message');
-- Direct RLS denies restricted reads and writes.
SET LOCAL ROLE authenticated;
SELECT
  count(*) AS restricted_profiles
FROM
  public.profiles \gset
SELECT
  count(*) AS restricted_posts
FROM
  public.posts \gset
SELECT
  count(*) AS restricted_swipes
FROM
  public.swipes \gset
SELECT
  count(*) AS restricted_threads
FROM
  public.threads \gset
SELECT
  count(*) AS restricted_messages
FROM
  public.messages \gset
RESET ROLE;
SELECT
  is(:restricted_profiles::int,
    0,
    'restricted direct profile read sees no rows');
SELECT
  is(:restricted_posts::int,
    0,
    'restricted direct post read sees no rows');
SELECT
  is(:restricted_swipes::int,
    0,
    'restricted direct swipe read sees no rows');
SELECT
  is(:restricted_threads::int,
    0,
    'restricted direct thread read sees no rows');
SELECT
  is(:restricted_messages::int,
    0,
    'restricted direct message read sees no rows');
SET LOCAL ROLE authenticated;
SELECT
  throws_ok($$ INSERT INTO public.messages(thread_id, sender_id, body) VALUES ('b8000000-0000-4000-8000-000000000001', 'f8000000-0000-4000-8000-000000000001', 'blocked') $$, '42501', NULL, 'restricted cannot insert message under RLS');
RESET ROLE;
-- Active user sees own profile/post and thread/message normally.
SELECT
  set_config('request.jwt.claims', '{"sub":"f8000000-0000-4000-8000-000000000002"}', TRUE);
SET LOCAL ROLE authenticated;
SELECT
  count(*) AS active_messages
FROM
  public.messages
WHERE
  thread_id = 'b8000000-0000-4000-8000-000000000001' \gset
RESET ROLE;
SELECT
  is(:active_messages::int,
    1,
    'active participant still reads visible message through RLS');
SELECT
  ok((
      SELECT
        handle = 'active-other'
      FROM
        public.get_my_profile()),
      'active user still reads profile RPC');
SELECT
  lives_ok($$ SELECT * FROM public.get_deck('all', 'recent', 25, TRUE, NULL, 20, NULL) $$, 'active user still reads deck RPC');
-- Expiry restores access on next request.
SELECT
  set_config('request.jwt.claims', '{"sub":"f8000000-0000-4000-8000-000000000001"}', TRUE);
UPDATE
  public.account_restrictions
SET
  suspended_until = now() - INTERVAL '1 minute'
WHERE
  user_id = 'f8000000-0000-4000-8000-000000000001';
SELECT
  lives_ok($$ SELECT * FROM public.get_my_profile() $$, 'expired suspension restores restricted user access');
SELECT
  lives_ok($$ SELECT * FROM public.get_my_account_standing() $$, 'expired standing check still works');
SELECT
  set_config('request.jwt.claims', '{"sub":"f8000000-0000-4000-8000-000000000003"}', TRUE);
SELECT
  ok((
      SELECT
        standing = 'banned'
      FROM
        public.get_my_account_standing()),
      'banned user reads banned standing');
SELECT
  lives_ok($$ SELECT public.delete_my_account() $$, 'restricted user can delete own account');
SELECT
  ok(NOT EXISTS (
      SELECT
        1
      FROM
        auth.users
      WHERE
        id = 'f8000000-0000-4000-8000-000000000003'), 'restricted account deletion removes auth user');
-- Background maintenance function remains callable without end-user JWT.
SELECT
  set_config('request.jwt.claims', '', TRUE);
SELECT
  lives_ok($$ SELECT public.expire_posts() $$, 'maintenance function remains callable without JWT');
SELECT
  *
FROM
  finish();
ROLLBACK;
