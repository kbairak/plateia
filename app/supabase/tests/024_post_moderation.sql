BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SET local search_path = extensions, public;
SELECT
  plan(43);
DELETE FROM public.moderation_actions;
DELETE FROM public.posts;
DELETE FROM public.moderation_allowlist;
-- Fixture users/profiles.
INSERT INTO auth.users(id, instance_id, aud, role, email, created_at, updated_at)
VALUES
  ('f3000000-0000-4000-8000-000000000001', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'post-mod@example.com', now(), now()),
('f3000000-0000-4000-8000-000000000002', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'post-author@example.com', now(), now()),
('f3000000-0000-4000-8000-000000000003', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'post-viewer@example.com', now(), now()),
('f3000000-0000-4000-8000-000000000004', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'post-reporter@example.com', now(), now());
INSERT INTO public.profiles(id, handle, location, area_label, languages)
VALUES
  ('f3000000-0000-4000-8000-000000000001', 'post-mod', extensions.st_point(23.7275, 37.9838)::extensions.geography, 'Exarchia', ARRAY['en']),
('f3000000-0000-4000-8000-000000000002', 'post-author', extensions.st_point(23.7275, 37.9838)::extensions.geography, 'Exarchia', ARRAY['en']),
('f3000000-0000-4000-8000-000000000003', 'post-viewer', extensions.st_point(23.7275, 37.9838)::extensions.geography, 'Exarchia', ARRAY['en']),
('f3000000-0000-4000-8000-000000000004', 'post-reporter', extensions.st_point(23.7275, 37.9838)::extensions.geography, 'Exarchia', ARRAY['en']);
-- Posts: open linked, closed linked, and unlinked.
INSERT INTO public.posts(id, author_id, text, lang, nsfw, is_remote, area_label, location, status, expires_at, created_at)
VALUES
  ('e3000000-0000-4000-8000-000000000001', 'f3000000-0000-4000-8000-000000000002', 'Post targeted by moderation', 'en', FALSE, FALSE, 'Exarchia', extensions.st_point(23.7275, 37.9838)::extensions.geography, 'open', now() + INTERVAL '5 days', now() - INTERVAL '1 day'),
('e3000000-0000-4000-8000-000000000002', 'f3000000-0000-4000-8000-000000000002', 'Closed post with resolved report', 'en', FALSE, TRUE, NULL, NULL, 'closed', now() + INTERVAL '5 days', now() - INTERVAL '2 days'),
('e3000000-0000-4000-8000-000000000003', 'f3000000-0000-4000-8000-000000000002', 'Unlinked post', 'en', FALSE, TRUE, NULL, NULL, 'open', now() + INTERVAL '5 days', now() - INTERVAL '1 day');
-- Direct thread with viewer message and a group for p_open.
INSERT INTO public.threads(id, post_id, kind, created_by, direct_key, created_at)
  VALUES ('b3000000-0000-4000-8000-000000000001', 'e3000000-0000-4000-8000-000000000001', 'direct', 'f3000000-0000-4000-8000-000000000002', 'f3000000-0000-4000-8000-000000000002:f3000000-0000-4000-8000-000000000003', now() - INTERVAL '1 day');
INSERT INTO public.thread_participants(thread_id, user_id, role)
VALUES
  ('b3000000-0000-4000-8000-000000000001', 'f3000000-0000-4000-8000-000000000002', 'member'),
('b3000000-0000-4000-8000-000000000001', 'f3000000-0000-4000-8000-000000000003', 'member');
INSERT INTO public.messages(id, thread_id, sender_id, body, created_at)
  VALUES ('a3000000-0000-4000-8000-000000000001', 'b3000000-0000-4000-8000-000000000001', 'f3000000-0000-4000-8000-000000000003', 'existing chat message', now() - INTERVAL '1 hour');
INSERT INTO public.swipes(user_id, post_id, direction)
  VALUES ('f3000000-0000-4000-8000-000000000003', 'e3000000-0000-4000-8000-000000000001', 'interested');
-- Open report cycle for p_open and resolved cycle for p_closed.
INSERT INTO public.report_cycles(id, post_id, opened_at, closed_at, resolution)
VALUES
  ('c3000000-0000-4000-8000-000000000001', 'e3000000-0000-4000-8000-000000000001', now() - INTERVAL '1 day', NULL, NULL),
('c3000000-0000-4000-8000-000000000002', 'e3000000-0000-4000-8000-000000000002', now() - INTERVAL '2 days', now() - INTERVAL '1 day', 'dismissed');
INSERT INTO public.reports(cycle_id, reporter_id, reason_code, details)
VALUES
  ('c3000000-0000-4000-8000-000000000001', 'f3000000-0000-4000-8000-000000000004', 'spam', 'open report'),
('c3000000-0000-4000-8000-000000000002', 'f3000000-0000-4000-8000-000000000004', 'spam', 'closed report');
INSERT INTO public.moderation_allowlist(user_id)
  VALUES ('f3000000-0000-4000-8000-000000000001');
-- Preconditions before hiding.
SELECT
  set_config('request.jwt.claims', '{"sub":"f3000000-0000-4000-8000-000000000002"}', TRUE);
SELECT
  ok((
      SELECT
        can_add_to_group
        AND NOT post_unavailable
        AND NOT post_moderation_hidden
      FROM
        public.get_thread('b3000000-0000-4000-8000-000000000001')),
      'visible post direct thread allows adding to group');
SELECT
  public.sync_post_group_members('e3000000-0000-4000-8000-000000000001', ARRAY['f3000000-0000-4000-8000-000000000003']::uuid[]);
CREATE temp TABLE group_id AS
SELECT
  id
FROM
  public.threads
WHERE
  kind = 'group'
  AND post_id = 'e3000000-0000-4000-8000-000000000001';
SELECT
  set_config('request.jwt.claims', '{"sub":"f3000000-0000-4000-8000-000000000004"}', TRUE);
SELECT
  ok(EXISTS (
      SELECT
        1
      FROM
        public.get_deck('all', 'recent', 25, TRUE, NULL, 20, NULL)
      WHERE
        post_id = 'e3000000-0000-4000-8000-000000000001'), 'visible post appears in deck');
-- Authorization and scope checks.
SELECT
  set_config('request.jwt.claims', '', TRUE);
SELECT
  throws_ok($$ SELECT public.moderator_set_post_hidden('e3000000-0000-4000-8000-000000000001', TRUE) $$, '28000', 'not_authenticated', 'unauthenticated hide rejected');
SELECT
  set_config('request.jwt.claims', '{"sub":"f3000000-0000-4000-8000-000000000003"}', TRUE);
SELECT
  throws_ok($$ SELECT public.moderator_set_post_hidden('e3000000-0000-4000-8000-000000000001', TRUE) $$, 'P0001', 'moderator_access_denied', 'non-moderator hide denied');
SELECT
  set_config('request.jwt.claims', '{"sub":"f3000000-0000-4000-8000-000000000001"}', TRUE);
SELECT
  throws_ok($$ SELECT public.moderator_set_post_hidden('e3000000-0000-4000-8000-000000000001', NULL) $$, '22023', 'invalid_hidden_state', 'null hidden state rejected');
SELECT
  throws_ok($$ SELECT public.moderator_set_post_hidden('e3000000-0000-4000-8000-000000000003', TRUE) $$, 'P0001', 'post_not_report_linked', 'unlinked post hide rejected');
SELECT
  throws_ok($$ SELECT public.moderator_set_post_hidden('a3000000-0000-4000-8000-000000000001', TRUE) $$, 'P0001', 'post_unavailable', 'non-post target rejected');
-- Hide p_open.
SELECT
  lives_ok($$ SELECT public.moderator_set_post_hidden('e3000000-0000-4000-8000-000000000001', TRUE) $$, 'report-linked post hidden');
SELECT
  ok((
      SELECT
        hidden_by = 'f3000000-0000-4000-8000-000000000001'
      FROM
        public.post_moderation_state
      WHERE
        post_id = 'e3000000-0000-4000-8000-000000000001'), 'hidden state stores actor');
SELECT
  ok((
      SELECT
        count(*) = 1
        AND bool_and(action_type = 'hide_post'
          AND actor_id = 'f3000000-0000-4000-8000-000000000001'
          AND post_id = 'e3000000-0000-4000-8000-000000000001'
          AND cycle_id IS NULL
          AND resolution IS NULL
          AND resulting_state = '{"moderation_hidden":true}'::jsonb)
      FROM
        public.moderation_actions),
      'hide audit recorded');
SELECT
  ok((
      SELECT
        status = 'open'::public.post_status
      FROM
        public.posts
      WHERE
        id = 'e3000000-0000-4000-8000-000000000001'), 'hide preserves lifecycle status');
SELECT
  ok((
      SELECT
        closed_at IS NULL
      FROM
        public.report_cycles
      WHERE
        id = 'c3000000-0000-4000-8000-000000000001'), 'hide does not resolve open cycle');
SELECT
  ok((
      SELECT
        bool_and(CYCLE -> 'post' ->> 'moderation_hidden' = 'true')
      FROM
        public.get_moderation_report_cycles(20, NULL)
      WHERE
        CYCLE ->> 'cycle_id' = 'c3000000-0000-4000-8000-000000000001'), 'moderation inbox reports hidden state');
SELECT
  throws_ok($$ SELECT public.moderator_set_post_hidden('e3000000-0000-4000-8000-000000000001', TRUE) $$, 'P0001', 'post_already_hidden', 'duplicate hide rejected');
SELECT
  is((
      SELECT
        count(*)::int
      FROM
        public.moderation_actions),
      1,
      'duplicate hide adds no audit row');
-- Hidden effects on normal reads.
SELECT
  set_config('request.jwt.claims', '{"sub":"f3000000-0000-4000-8000-000000000004"}', TRUE);
SELECT
  ok(NOT EXISTS (
      SELECT
        1
      FROM
        public.get_deck('all', 'recent', 25, TRUE, NULL, 20, NULL)
      WHERE
        post_id = 'e3000000-0000-4000-8000-000000000001'), 'hidden post excluded from deck');
SELECT
  set_config('request.jwt.claims', '{"sub":"f3000000-0000-4000-8000-000000000003"}', TRUE);
SELECT
  is((
      SELECT
        count(*)::int
      FROM
        public.get_interested(20, NULL)
      WHERE
        post_id = 'e3000000-0000-4000-8000-000000000001'), 0, 'hidden post excluded from interested');
SELECT
  is((
      SELECT
        public.count_my_interested()),
      0,
      'hidden post excluded from interested count');
SELECT
  throws_ok($$ SELECT public.swipe_post('e3000000-0000-4000-8000-000000000001', 'skipped') $$, 'P0001', 'post_unavailable', 'hidden post cannot be swiped');
SELECT
  throws_ok($$ SELECT public.start_chat('e3000000-0000-4000-8000-000000000001') $$, 'P0001', 'post_unavailable', 'hidden post cannot start chat');
SELECT
  set_config('request.jwt.claims', '{"sub":"f3000000-0000-4000-8000-000000000004"}', TRUE);
SELECT
  throws_ok($$ SELECT public.report_post('e3000000-0000-4000-8000-000000000001', 'spam', NULL) $$, 'P0001', 'post_unavailable', 'hidden post cannot be reported');
-- Hidden effects on thread/group/chat surfaces.
SELECT
  set_config('request.jwt.claims', '{"sub":"f3000000-0000-4000-8000-000000000003"}', TRUE);
SELECT
  ok((
      SELECT
        post_unavailable
        AND post_excerpt IS NULL
        AND post_moderation_hidden
      FROM
        public.get_thread('b3000000-0000-4000-8000-000000000001')),
      'hidden post thread detail exposes unavailable placeholder');
SELECT
  ok((
      SELECT
        post_unavailable
        AND post_excerpt IS NULL
      FROM
        public.get_my_threads(20, NULL)
      WHERE
        thread_id = 'b3000000-0000-4000-8000-000000000001'), 'hidden post thread list exposes unavailable placeholder');
SELECT
  set_config('request.jwt.claims', '{"sub":"f3000000-0000-4000-8000-000000000002"}', TRUE);
SELECT
  ok((
      SELECT
        count(*) = 1
        AND bool_and(moderation_hidden)
        AND bool_and(text = 'Post targeted by moderation')
      FROM
        public.get_my_posts()
      WHERE
        id = 'e3000000-0000-4000-8000-000000000001'), 'My Posts exposes hidden boolean and keeps text');
SELECT
  throws_ok($$ SELECT public.close_post('e3000000-0000-4000-8000-000000000001') $$, 'P0001', 'not_closable', 'hidden post cannot be closed by author');
SELECT
  throws_ok($$ SELECT public.set_post_nsfw('e3000000-0000-4000-8000-000000000001', TRUE) $$, 'P0001', 'not_editable', 'hidden post cannot change NSFW');
SELECT
  throws_ok($$ SELECT public.add_peer_to_post_group('b3000000-0000-4000-8000-000000000001') $$, 'P0001', 'post_unavailable', 'hidden post blocks add peer to group');
SELECT
  set_config('request.jwt.claims', '{"sub":"f3000000-0000-4000-8000-000000000001"}', TRUE);
SELECT
  lives_ok($$ SELECT public.moderator_set_post_hidden('e3000000-0000-4000-8000-000000000002', TRUE) $$, 'closed report-linked post hidden');
SELECT
  set_config('request.jwt.claims', '{"sub":"f3000000-0000-4000-8000-000000000002"}', TRUE);
SELECT
  throws_ok($$ SELECT public.ensure_post_group('e3000000-0000-4000-8000-000000000002') $$, 'P0001', 'post_unavailable', 'hidden post blocks new group creation');
SELECT
  is((
      SELECT
        public.ensure_post_group('e3000000-0000-4000-8000-000000000001')),
(
        SELECT
          id
        FROM
          group_id),
        'hidden post returns existing group');
SELECT
  lives_ok($$ SELECT public.sync_post_group_members('e3000000-0000-4000-8000-000000000001', ARRAY[]::uuid[]) $$, 'hidden post permits group-member removal');
SELECT
  ok((
      SELECT
        left_at IS NOT NULL
      FROM
        public.thread_participants
      WHERE
        thread_id =(
          SELECT
            id
          FROM
            group_id)
          AND user_id = 'f3000000-0000-4000-8000-000000000003'),
        'removed member marked left/removed');
SELECT
  throws_ok($$ SELECT public.sync_post_group_members('e3000000-0000-4000-8000-000000000001', ARRAY['f3000000-0000-4000-8000-000000000003']::uuid[]) $$, 'P0001', 'post_unavailable', 'hidden post blocks group-member addition');
-- Existing chat message sending still works while hidden.
SELECT
  set_config('request.jwt.claims', '{"sub":"f3000000-0000-4000-8000-000000000003"}', TRUE);
SET LOCAL ROLE authenticated;
INSERT INTO public.messages(thread_id, sender_id, body)
  VALUES ('b3000000-0000-4000-8000-000000000001', 'f3000000-0000-4000-8000-000000000003', 'message while hidden');
RESET ROLE;
SELECT
  ok((
      SELECT
        count(*) = 1
      FROM
        public.messages
      WHERE
        body = 'message while hidden'), 'existing chat can send while post is hidden');
-- Restore closed post linked to resolved cycle.
SELECT
  set_config('request.jwt.claims', '{"sub":"f3000000-0000-4000-8000-000000000001"}', TRUE);
SELECT
  ok((
      SELECT
        status = 'closed'::public.post_status
        AND EXISTS (
          SELECT
            1
          FROM
            public.post_moderation_state pms
          WHERE
            pms.post_id = id)
        FROM
          public.posts
        WHERE
          id = 'e3000000-0000-4000-8000-000000000002'), 'closed post hidden without lifecycle change');
SELECT
  lives_ok($$ SELECT public.moderator_set_post_hidden('e3000000-0000-4000-8000-000000000002', FALSE) $$, 'closed post restored');
SELECT
  ok((
      SELECT
        NOT EXISTS (
          SELECT
            1
          FROM
            public.post_moderation_state pms
          WHERE
            pms.post_id = id)
          AND status = 'closed'::public.post_status
        FROM
          public.posts
        WHERE
          id = 'e3000000-0000-4000-8000-000000000002'), 'restore clears only hidden state');
SELECT
  ok((
      SELECT
        count(*) = 2
        AND bool_and(actor_id = 'f3000000-0000-4000-8000-000000000001')
      FROM
        public.moderation_actions
      WHERE
        post_id = 'e3000000-0000-4000-8000-000000000002'), 'hide and restore audited');
SELECT
  throws_ok($$ SELECT public.moderator_set_post_hidden('e3000000-0000-4000-8000-000000000002', FALSE) $$, 'P0001', 'post_not_hidden', 'restore visible post rejected');
-- Deleting a hidden post cascades state but retains audit IDs.
SELECT
  lives_ok($$ SELECT public.moderator_set_post_hidden('e3000000-0000-4000-8000-000000000001', FALSE) $$, 'open post restored');
SELECT
  lives_ok($$ SELECT public.moderator_set_post_hidden('e3000000-0000-4000-8000-000000000001', TRUE) $$, 'open post hidden again before deletion');
DELETE FROM public.posts
WHERE id = 'e3000000-0000-4000-8000-000000000001';
SELECT
  ok(NOT EXISTS (
      SELECT
        1
      FROM
        public.post_moderation_state
      WHERE
        post_id = 'e3000000-0000-4000-8000-000000000001'), 'deleting post drops hidden state');
SELECT
  ok((
      SELECT
        count(*) >= 2
        AND bool_and(post_id = 'e3000000-0000-4000-8000-000000000001')
      FROM
        public.moderation_actions
      WHERE
        post_id = 'e3000000-0000-4000-8000-000000000001'), 'deleting post retains hide/restore audit IDs');
SELECT
  *
FROM
  finish();
ROLLBACK;
