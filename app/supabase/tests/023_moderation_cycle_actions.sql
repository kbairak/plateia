BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SET local search_path = extensions, public;
SELECT
  plan(24);
DELETE FROM public.report_cycles;
DELETE FROM public.moderation_actions;
DELETE FROM public.moderation_allowlist;
-- Fixture users.
INSERT INTO auth.users(id, instance_id, aud, role, email, created_at, updated_at)
VALUES
  ('f2000000-0000-4000-8000-000000000001', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'mod-resolver@example.com', now(), now()),
('f2000000-0000-4000-8000-000000000002', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'mod-author@example.com', now(), now()),
('f2000000-0000-4000-8000-000000000003', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'mod-reporter@example.com', now(), now());
INSERT INTO public.profiles(id, handle, languages)
VALUES
  ('f2000000-0000-4000-8000-000000000001', 'resolver', ARRAY['en']),
('f2000000-0000-4000-8000-000000000002', 'author', ARRAY['en']),
('f2000000-0000-4000-8000-000000000003', 'reporter', ARRAY['en']);
-- Post and message targets.
INSERT INTO public.posts(id, author_id, text, lang, nsfw, is_remote, status, expires_at, created_at)
VALUES
  ('e2000000-0000-4000-8000-000000000001', 'f2000000-0000-4000-8000-000000000002', 'Cycle action post', 'en', FALSE, TRUE, 'open', now() + INTERVAL '5 days', now() - INTERVAL '2 days'),
('e2000000-0000-4000-8000-000000000002', 'f2000000-0000-4000-8000-000000000002', 'Message linked post', 'en', FALSE, TRUE, 'open', now() + INTERVAL '5 days', now() - INTERVAL '2 days');
INSERT INTO public.threads(id, post_id, kind, created_by, direct_key, created_at)
  VALUES ('b2000000-0000-4000-8000-000000000001', 'e2000000-0000-4000-8000-000000000002', 'direct', 'f2000000-0000-4000-8000-000000000002', 'f2000000-0000-4000-8000-000000000002:f2000000-0000-4000-8000-000000000003', now() - INTERVAL '1 day');
INSERT INTO public.thread_participants(thread_id, user_id, role)
VALUES
  ('b2000000-0000-4000-8000-000000000001', 'f2000000-0000-4000-8000-000000000002', 'member'),
('b2000000-0000-4000-8000-000000000001', 'f2000000-0000-4000-8000-000000000003', 'member');
INSERT INTO public.messages(id, thread_id, sender_id, body, created_at)
  VALUES ('a2000000-0000-4000-8000-000000000001', 'b2000000-0000-4000-8000-000000000001', 'f2000000-0000-4000-8000-000000000002', 'reported message', now() - INTERVAL '1 hour');
-- Open post and message cycles with one report each.
INSERT INTO public.report_cycles(id, post_id, message_id, opened_at)
VALUES
  ('c2000000-0000-4000-8000-000000000001', 'e2000000-0000-4000-8000-000000000001', NULL, now() - INTERVAL '2 days'),
('c2000000-0000-4000-8000-000000000002', NULL, 'a2000000-0000-4000-8000-000000000001', now() - INTERVAL '1 day');
INSERT INTO public.reports(cycle_id, reporter_id, reason_code, details)
VALUES
  ('c2000000-0000-4000-8000-000000000001', 'f2000000-0000-4000-8000-000000000003', 'spam', 'post report'),
('c2000000-0000-4000-8000-000000000002', 'f2000000-0000-4000-8000-000000000003', 'hate', 'message report');
-- Privileges and authorization.
SELECT
  is(has_table_privilege('authenticated', 'public.moderation_actions', 'SELECT'),
    FALSE,
    'authenticated cannot read moderation_actions');
SELECT
  is(has_function_privilege('anon', 'public.moderator_resolve_report_cycle(uuid,text,boolean)', 'EXECUTE'),
    FALSE,
    'anon cannot execute resolve RPC');
SELECT
  is(has_function_privilege('authenticated', 'public.moderator_resolve_report_cycle(uuid,text,boolean)', 'EXECUTE'),
    TRUE,
    'authenticated can execute resolve RPC');
SELECT
  set_config('request.jwt.claims', '', TRUE);
SELECT
  throws_ok($$ SELECT public.moderator_resolve_report_cycle('c2000000-0000-4000-8000-000000000001', 'dismissed') $$, '28000', 'not_authenticated', 'unauthenticated resolve rejected');
SELECT
  set_config('request.jwt.claims', '{"sub":"f2000000-0000-4000-8000-000000000003"}', TRUE);
SELECT
  throws_ok($$ SELECT public.moderator_resolve_report_cycle('c2000000-0000-4000-8000-000000000001', 'dismissed') $$, 'P0001', 'moderator_access_denied', 'non-moderator resolve denied');
INSERT INTO public.moderation_allowlist(user_id)
  VALUES ('f2000000-0000-4000-8000-000000000001');
SELECT
  set_config('request.jwt.claims', '{"sub":"f2000000-0000-4000-8000-000000000001"}', TRUE);
SELECT
  throws_ok($$ SELECT public.moderator_resolve_report_cycle('c2000000-0000-4000-8000-000000000001', 'bogus') $$, '22023', 'invalid_resolution', 'invalid resolution outcome rejected');
SELECT
  throws_ok($$ SELECT public.moderator_resolve_report_cycle('c2000000-0000-4000-8000-000000000099', 'dismissed') $$, 'P0001', 'report_cycle_unavailable', 'unknown cycle rejected');
-- Resolve post cycle as dismissed.
SELECT
  lives_ok($$ SELECT public.moderator_resolve_report_cycle('c2000000-0000-4000-8000-000000000001', 'dismissed') $$, 'post cycle dismissed');
SELECT
  ok((
      SELECT
        closed_at IS NOT NULL
        AND resolution = 'dismissed'
        AND resolved_by = 'f2000000-0000-4000-8000-000000000001'
      FROM
        public.report_cycles
      WHERE
        id = 'c2000000-0000-4000-8000-000000000001'), 'post cycle resolution fields stored');
SELECT
  ok((
      SELECT
        count(*) = 1
        AND bool_and(action_type = 'resolve_cycle'
          AND actor_id = 'f2000000-0000-4000-8000-000000000001'
          AND cycle_id = 'c2000000-0000-4000-8000-000000000001'
          AND post_id = 'e2000000-0000-4000-8000-000000000001'
          AND resolution = 'dismissed'
          AND resulting_state = '{"status":"closed","resolution":"dismissed"}'::jsonb)
      FROM
        public.moderation_actions),
      'post cycle audit row recorded');
SELECT
  ok(NOT EXISTS (
      SELECT
        1
      FROM
        public.get_moderation_report_cycles(20, NULL)
      WHERE
        CYCLE ->> 'cycle_id' = 'c2000000-0000-4000-8000-000000000001'), 'resolved cycle leaves inbox');
SELECT
  ok((
      SELECT
        status = 'open'::public.post_status
        AND NOT EXISTS (
          SELECT
            1
          FROM
            public.post_moderation_state pms
          WHERE
            pms.post_id = id)
        FROM
          public.posts
        WHERE
          id = 'e2000000-0000-4000-8000-000000000001'), 'resolution does not change post state');
SELECT
  throws_ok($$ SELECT public.moderator_resolve_report_cycle('c2000000-0000-4000-8000-000000000001', 'actioned') $$, 'P0001', 'report_cycle_already_resolved', 'already resolved cycle rejected');
SELECT
  is((
      SELECT
        count(*)::int
      FROM
        public.moderation_actions),
      1,
      'stale resolve adds no audit row');
-- Resolve message cycle as actioned.
SELECT
  lives_ok($$ SELECT public.moderator_resolve_report_cycle('c2000000-0000-4000-8000-000000000002', 'actioned') $$, 'message cycle actioned');
SELECT
  ok((
      SELECT
        closed_at IS NOT NULL
        AND resolution = 'actioned'
        AND resolved_by = 'f2000000-0000-4000-8000-000000000001'
      FROM
        public.report_cycles
      WHERE
        id = 'c2000000-0000-4000-8000-000000000002'), 'message cycle resolution fields stored');
SELECT
  ok((
      SELECT
        count(*) = 1
        AND bool_and(actor_id = 'f2000000-0000-4000-8000-000000000001'
          AND cycle_id = 'c2000000-0000-4000-8000-000000000002'
          AND post_id IS NULL
          AND resolution = 'actioned')
      FROM
        public.moderation_actions
      WHERE
        cycle_id = 'c2000000-0000-4000-8000-000000000002'), 'message cycle audit row uses null post id');
SELECT
  is((
      SELECT
        count(*)::int
      FROM
        public.messages
      WHERE
        id = 'a2000000-0000-4000-8000-000000000001'), 1, 'resolution does not delete message');
-- A fresh report after close creates a new cycle and does not attach to the closed one.
SELECT
  set_config('request.jwt.claims', '{"sub":"f2000000-0000-4000-8000-000000000003"}', TRUE);
SELECT
  lives_ok($$ SELECT public.report_post('e2000000-0000-4000-8000-000000000001', 'spam', NULL) $$, 'report after resolution succeeds');
SELECT
  ok((
      SELECT
        count(*) = 2
        AND count(*) FILTER (WHERE closed_at IS NULL) = 1
      FROM
        public.report_cycles
      WHERE
        post_id = 'e2000000-0000-4000-8000-000000000001'), 'fresh open cycle created after resolution');
SELECT
  ok((
      SELECT
        count(*) = 1
      FROM
        public.reports r
        JOIN public.report_cycles rc ON rc.id = r.cycle_id
      WHERE
        r.reporter_id = 'f2000000-0000-4000-8000-000000000003'
        AND rc.post_id = 'e2000000-0000-4000-8000-000000000001'
        AND rc.closed_at IS NULL),
      'new report belongs to open cycle only');
-- Target deletion retains audit IDs; moderator deletion nulls only actor.
SELECT
  set_config('request.jwt.claims', '{"sub":"f2000000-0000-4000-8000-000000000001"}', TRUE);
DELETE FROM public.posts
WHERE id = 'e2000000-0000-4000-8000-000000000001';
SELECT
  ok((
      SELECT
        count(*) = 1
        AND bool_and(cycle_id = 'c2000000-0000-4000-8000-000000000001'
          AND post_id = 'e2000000-0000-4000-8000-000000000001')
      FROM
        public.moderation_actions
      WHERE
        cycle_id = 'c2000000-0000-4000-8000-000000000001'), 'post deletion retains resolve audit identifiers');
DELETE FROM public.moderation_allowlist
WHERE user_id = 'f2000000-0000-4000-8000-000000000001';
SELECT
  throws_ok($$ SELECT public.moderator_resolve_report_cycle('c2000000-0000-4000-8000-000000000001', 'dismissed') $$, 'P0001', 'moderator_access_denied', 'revoked moderator resolve denied');
DELETE FROM auth.users
WHERE id = 'f2000000-0000-4000-8000-000000000001';
SELECT
  ok((
      SELECT
        count(*) = 2
        AND bool_and(actor_id IS NULL)
      FROM
        public.moderation_actions),
      'moderator deletion nulls actor but retains audit rows');
SELECT
  *
FROM
  finish();
ROLLBACK;
