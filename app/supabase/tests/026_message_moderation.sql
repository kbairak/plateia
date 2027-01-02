BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SET local search_path = extensions, public;
SELECT
  plan(34);
DELETE FROM public.moderation_actions;
DELETE FROM public.report_cycles;
DELETE FROM public.message_moderation_state;
DELETE FROM public.moderation_allowlist;
-- Fixture users/profiles.
INSERT INTO auth.users(id, instance_id, aud, role, email, created_at, updated_at)
VALUES
  ('f5000000-0000-4000-8000-000000000001', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'msg-mod@example.com', now(), now()),
('f5000000-0000-4000-8000-000000000002', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'msg-author@example.com', now(), now()),
('f5000000-0000-4000-8000-000000000003', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'msg-viewer@example.com', now(), now());
INSERT INTO public.profiles(id, handle, languages)
VALUES
  ('f5000000-0000-4000-8000-000000000001', 'msg-mod', ARRAY['en']),
('f5000000-0000-4000-8000-000000000002', 'msg-author', ARRAY['en']),
('f5000000-0000-4000-8000-000000000003', 'msg-viewer', ARRAY['en']);
-- Direct thread and messages: older unlinked, visible context, hidden target latest.
INSERT INTO public.threads(id, kind, created_by, direct_key, created_at)
  VALUES ('b5000000-0000-4000-8000-000000000001', 'direct', 'f5000000-0000-4000-8000-000000000002', 'f5000000-0000-4000-8000-000000000002:f5000000-0000-4000-8000-000000000003', now() - INTERVAL '1 day');
INSERT INTO public.thread_participants(thread_id, user_id, role)
VALUES
  ('b5000000-0000-4000-8000-000000000001', 'f5000000-0000-4000-8000-000000000002', 'member'),
('b5000000-0000-4000-8000-000000000001', 'f5000000-0000-4000-8000-000000000003', 'member');
INSERT INTO public.messages(id, thread_id, sender_id, body, created_at)
VALUES
  ('a5000000-0000-4000-8000-000000000001', 'b5000000-0000-4000-8000-000000000001', 'f5000000-0000-4000-8000-000000000002', 'unlinked older message', now() - INTERVAL '3 hours'),
('a5000000-0000-4000-8000-000000000002', 'b5000000-0000-4000-8000-000000000001', 'f5000000-0000-4000-8000-000000000002', 'visible before message', now() - INTERVAL '2 hours'),
('a5000000-0000-4000-8000-000000000003', 'b5000000-0000-4000-8000-000000000001', 'f5000000-0000-4000-8000-000000000002', 'reported hidden target', now() - INTERVAL '1 hour');
-- Open report cycle linked to the latest target message; older message a500...002 is not target.
INSERT INTO public.report_cycles(id, message_id, opened_at)
  VALUES ('c5000000-0000-4000-8000-000000000001', 'a5000000-0000-4000-8000-000000000003', now() - INTERVAL '1 hour');
INSERT INTO public.reports(cycle_id, reporter_id, reason_code, details)
  VALUES ('c5000000-0000-4000-8000-000000000001', 'f5000000-0000-4000-8000-000000000003', 'harassment', 'message report');
INSERT INTO public.moderation_allowlist(user_id)
  VALUES ('f5000000-0000-4000-8000-000000000001');
-- Privileges and authorization.
SELECT
  is(has_table_privilege('authenticated', 'public.message_moderation_state', 'SELECT'),
    FALSE,
    'authenticated cannot read message_moderation_state');
SELECT
  is(has_function_privilege('anon', 'public.moderator_set_message_hidden(uuid,boolean,boolean)', 'EXECUTE'),
    FALSE,
    'anon cannot execute message hide RPC');
SELECT
  is(has_function_privilege('authenticated', 'public.moderator_set_message_hidden(uuid,boolean,boolean)', 'EXECUTE'),
    TRUE,
    'authenticated can execute message hide RPC');
SELECT
  is(has_function_privilege('anon', 'public.get_thread_messages(uuid)', 'EXECUTE'),
    FALSE,
    'anon cannot execute thread messages RPC');
SELECT
  is(has_function_privilege('authenticated', 'public.get_thread_messages(uuid)', 'EXECUTE'),
    TRUE,
    'authenticated can execute thread messages RPC');
SELECT
  set_config('request.jwt.claims', '', TRUE);
SELECT
  throws_ok($$ SELECT public.moderator_set_message_hidden('a5000000-0000-4000-8000-000000000003', TRUE) $$, '28000', 'not_authenticated', 'unauthenticated hide rejected');
SELECT
  set_config('request.jwt.claims', '{"sub":"f5000000-0000-4000-8000-000000000003"}', TRUE);
SELECT
  throws_ok($$ SELECT public.moderator_set_message_hidden('a5000000-0000-4000-8000-000000000003', TRUE) $$, 'P0001', 'moderator_access_denied', 'non-moderator hide denied');
SELECT
  set_config('request.jwt.claims', '{"sub":"f5000000-0000-4000-8000-000000000001"}', TRUE);
SELECT
  throws_ok($$ SELECT public.moderator_set_message_hidden('a5000000-0000-4000-8000-000000000003', NULL) $$, '22023', 'invalid_hidden_state', 'null hidden state rejected');
SELECT
  throws_ok($$ SELECT public.moderator_set_message_hidden('a5000000-0000-4000-8000-000000000002', TRUE) $$, 'P0001', 'message_not_report_linked', 'unlinked message hide rejected');
SELECT
  throws_ok($$ SELECT public.moderator_set_message_hidden('e5000000-0000-4000-8000-000000000001', TRUE) $$, 'P0001', 'message_unavailable', 'non-message target rejected');
-- Hide target message.
SELECT
  lives_ok($$ SELECT public.moderator_set_message_hidden('a5000000-0000-4000-8000-000000000003', TRUE) $$, 'report-linked message hidden');
SELECT
  ok((
      SELECT
        hidden_by = 'f5000000-0000-4000-8000-000000000001'
      FROM
        public.message_moderation_state
      WHERE
        message_id = 'a5000000-0000-4000-8000-000000000003'), 'message hidden state stores actor');
SELECT
  ok((
      SELECT
        count(*) = 1
        AND bool_and(action_type = 'hide_message'
          AND actor_id = 'f5000000-0000-4000-8000-000000000001'
          AND message_id = 'a5000000-0000-4000-8000-000000000003'
          AND cycle_id IS NULL
          AND post_id IS NULL
          AND resolution IS NULL
          AND resulting_state = '{"moderation_hidden":true}'::jsonb)
      FROM
        public.moderation_actions),
      'hide message audit recorded');
SELECT
  ok((
      SELECT
        body = 'reported hidden target'
      FROM
        public.messages
      WHERE
        id = 'a5000000-0000-4000-8000-000000000003'), 'hide preserves stored message body');
SELECT
  ok((
      SELECT
        closed_at IS NULL
      FROM
        public.report_cycles
      WHERE
        id = 'c5000000-0000-4000-8000-000000000001'), 'hide does not resolve open cycle');
SELECT
  set_config('request.jwt.claims', '{"sub":"f5000000-0000-4000-8000-000000000003"}', TRUE);
SELECT
  throws_ok($$ SELECT public.report_message('a5000000-0000-4000-8000-000000000003', 'spam', NULL) $$, 'P0001', 'message_unavailable', 'hidden message report rejected');
-- Duplicate hide rejected without audit.
SELECT
  set_config('request.jwt.claims', '{"sub":"f5000000-0000-4000-8000-000000000001"}', TRUE);
SELECT
  throws_ok($$ SELECT public.moderator_set_message_hidden('a5000000-0000-4000-8000-000000000003', TRUE) $$, 'P0001', 'message_already_hidden', 'duplicate hide rejected');
SELECT
  is((
      SELECT
        count(*)::int
      FROM
        public.moderation_actions),
      1,
      'duplicate hide adds no audit row');
-- Direct participant RLS hides the raw row for both recipient and sender.
SET LOCAL ROLE authenticated;
SELECT
  set_config('request.jwt.claims', '{"sub":"f5000000-0000-4000-8000-000000000003"}', TRUE);
SELECT
  count(*) AS viewer_hidden_rows
FROM
  public.messages
WHERE
  id = 'a5000000-0000-4000-8000-000000000003' \gset
RESET ROLE;
SELECT
  is(:viewer_hidden_rows::int,
    0,
    'recipient cannot directly read hidden message row');
SET LOCAL ROLE authenticated;
SELECT
  set_config('request.jwt.claims', '{"sub":"f5000000-0000-4000-8000-000000000002"}', TRUE);
SELECT
  count(*) AS sender_hidden_rows
FROM
  public.messages
WHERE
  id = 'a5000000-0000-4000-8000-000000000003' \gset
RESET ROLE;
SELECT
  is(:sender_hidden_rows::int,
    0,
    'sender cannot directly read hidden message row');
-- Normal tombstone RPC returns metadata and null body to both participants.
SELECT
  set_config('request.jwt.claims', '{"sub":"f5000000-0000-4000-8000-000000000003"}', TRUE);
SELECT
  ok((
      SELECT
        body IS NULL
        AND moderation_hidden
        AND sender_id = 'f5000000-0000-4000-8000-000000000002'
        AND created_at IS NOT NULL
      FROM
        public.get_thread_messages('b5000000-0000-4000-8000-000000000001')
      WHERE
        id = 'a5000000-0000-4000-8000-000000000003'), 'recipient history RPC returns tombstone with metadata');
SELECT
  ok((
      SELECT
        body = 'visible before message'
        AND NOT moderation_hidden
      FROM
        public.get_thread_messages('b5000000-0000-4000-8000-000000000001')
      WHERE
        id = 'a5000000-0000-4000-8000-000000000002'), 'visible history messages retain bodies');
SELECT
  set_config('request.jwt.claims', '{"sub":"f5000000-0000-4000-8000-000000000002"}', TRUE);
SELECT
  ok((
      SELECT
        body IS NULL
        AND moderation_hidden
      FROM
        public.get_thread_messages('b5000000-0000-4000-8000-000000000001')
      WHERE
        id = 'a5000000-0000-4000-8000-000000000003'), 'sender history RPC also returns tombstone');
-- Chat list hides latest body and marks hidden latest.
SELECT
  ok((
      SELECT
        last_body IS NULL
        AND last_message_moderation_hidden
        AND last_at IS NOT NULL
      FROM
        public.get_my_threads(20, NULL)
      WHERE
        thread_id = 'b5000000-0000-4000-8000-000000000001'), 'chat list suppresses hidden latest body');
-- Moderation inbox exposes original body plus hidden flags.
SELECT
  set_config('request.jwt.claims', '{"sub":"f5000000-0000-4000-8000-000000000001"}', TRUE);
SELECT
  ok((
      SELECT
        CYCLE -> 'message' ->> 'moderation_hidden' = 'true'
        AND EXISTS (
          SELECT
            1
          FROM
            jsonb_array_elements(CYCLE -> 'message' -> 'messages') m
          WHERE
            m ->> 'id' = 'a5000000-0000-4000-8000-000000000003'
            AND (m ->> 'moderation_hidden')::boolean = TRUE
            AND m ->> 'body' = 'reported hidden target')
        FROM
          public.get_moderation_report_cycles(20, NULL)
        WHERE
          CYCLE ->> 'cycle_id' = 'c5000000-0000-4000-8000-000000000001'), 'moderation inbox keeps original body and marks target hidden');
-- Restore message.
SELECT
  lives_ok($$ SELECT public.moderator_set_message_hidden('a5000000-0000-4000-8000-000000000003', FALSE) $$, 'message restored');
SELECT
  ok(NOT EXISTS (
      SELECT
        1
      FROM
        public.message_moderation_state
      WHERE
        message_id = 'a5000000-0000-4000-8000-000000000003'), 'restore deletes hidden state');
SELECT
  ok((
      SELECT
        count(*) = 2
        AND bool_and(actor_id = 'f5000000-0000-4000-8000-000000000001')
      FROM
        public.moderation_actions
      WHERE
        message_id = 'a5000000-0000-4000-8000-000000000003'), 'hide and restore audited');
SELECT
  throws_ok($$ SELECT public.moderator_set_message_hidden('a5000000-0000-4000-8000-000000000003', FALSE) $$, 'P0001', 'message_not_hidden', 'restore visible message rejected');
SELECT
  set_config('request.jwt.claims', '{"sub":"f5000000-0000-4000-8000-000000000003"}', TRUE);
SELECT
  ok((
      SELECT
        body = 'reported hidden target'
        AND NOT moderation_hidden
      FROM
        public.get_thread_messages('b5000000-0000-4000-8000-000000000001')
      WHERE
        id = 'a5000000-0000-4000-8000-000000000003'), 'restore reveals original body through normal RPC');
-- Resolve then hide again through Studio-style RPC (historical cycle still allows moderation).
SELECT
  set_config('request.jwt.claims', '{"sub":"f5000000-0000-4000-8000-000000000001"}', TRUE);
SELECT
  public.moderator_resolve_report_cycle('c5000000-0000-4000-8000-000000000001', 'actioned');
SELECT
  lives_ok($$ SELECT public.moderator_set_message_hidden('a5000000-0000-4000-8000-000000000003', TRUE) $$, 'resolved-cycle message hidden again');
-- Deleting message cascades state but retains audit IDs; deleting moderator nulls actor only.
DELETE FROM public.messages
WHERE id = 'a5000000-0000-4000-8000-000000000003';
SELECT
  ok(NOT EXISTS (
      SELECT
        1
      FROM
        public.message_moderation_state
      WHERE
        message_id = 'a5000000-0000-4000-8000-000000000003'), 'deleting message drops hidden state');
SELECT
  ok((
      SELECT
        count(*) = 3
        AND bool_and(message_id = 'a5000000-0000-4000-8000-000000000003')
      FROM
        public.moderation_actions
      WHERE
        message_id = 'a5000000-0000-4000-8000-000000000003'), 'deleting message retains hide/restore audit IDs');
DELETE FROM public.moderation_allowlist
WHERE user_id = 'f5000000-0000-4000-8000-000000000001';
DELETE FROM auth.users
WHERE id = 'f5000000-0000-4000-8000-000000000001';
SELECT
  ok((
      SELECT
        count(*) = 3
        AND bool_and(actor_id IS NULL)
      FROM
        public.moderation_actions
      WHERE
        message_id = 'a5000000-0000-4000-8000-000000000003'), 'moderator deletion nulls message action actor only');
SELECT
  *
FROM
  finish();
ROLLBACK;
