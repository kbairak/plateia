BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SET local search_path = extensions, public;
SELECT
  plan(30);
-- Isolate from any report fixtures left by previous local/E2E runs inside this rolled-back transaction.
DELETE FROM public.report_cycles;
-- Fixture users/profiles.
INSERT INTO auth.users(id, instance_id, aud, role, email, created_at, updated_at)
VALUES
  ('f1000000-0000-4000-8000-000000000001', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'moderator@example.com', now(), now()),
('f1000000-0000-4000-8000-000000000002', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'reporter-one@example.com', now(), now()),
('f1000000-0000-4000-8000-000000000003', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'reporter-two@example.com', now(), now()),
('f1000000-0000-4000-8000-000000000004', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'author-one@example.com', now(), now()),
('f1000000-0000-4000-8000-000000000005', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'reporter-three@example.com', now(), now());
INSERT INTO public.profiles(id, handle, languages)
VALUES
  ('f1000000-0000-4000-8000-000000000001', 'moderator', ARRAY['en']),
('f1000000-0000-4000-8000-000000000002', 'reporter-one', ARRAY['en']),
('f1000000-0000-4000-8000-000000000003', 'reporter-two', ARRAY['en']),
('f1000000-0000-4000-8000-000000000004', 'author-one', ARRAY['en']),
('f1000000-0000-4000-8000-000000000005', 'reporter-three', ARRAY['en']);
-- Posts: three report targets, one empty-cycle target, and a long linked post.
INSERT INTO public.posts(id, author_id, text, lang, nsfw, is_remote, area_label, location, status, expires_at, created_at)
VALUES
  ('e1000000-0000-4000-8000-000000000001', 'f1000000-0000-4000-8000-000000000004', 'Reported post one', 'en', FALSE, FALSE, 'Area One', extensions.st_point(23.7275, 37.9838)::extensions.geography, 'open', now() + INTERVAL '5 days', now() - INTERVAL '10 days'),
('e1000000-0000-4000-8000-000000000002', 'f1000000-0000-4000-8000-000000000004', 'Reported post two', 'en', FALSE, TRUE, NULL, NULL, 'open', now() + INTERVAL '5 days', now() - INTERVAL '9 days'),
('e1000000-0000-4000-8000-000000000003', 'f1000000-0000-4000-8000-000000000004', 'Reported post three', 'en', FALSE, TRUE, NULL, NULL, 'closed', now() + INTERVAL '5 days', now() - INTERVAL '8 days'),
('e1000000-0000-4000-8000-000000000004', 'f1000000-0000-4000-8000-000000000004', 'Empty cycle post', 'en', FALSE, TRUE, NULL, NULL, 'open', now() + INTERVAL '5 days', now() - INTERVAL '7 days'),
('e1000000-0000-4000-8000-000000000005', 'f1000000-0000-4000-8000-000000000004', repeat('linked-post-excerpt-', 20), 'en', FALSE, TRUE, NULL, NULL, 'open', now() + INTERVAL '5 days', now() - INTERVAL '6 days');
-- Direct thread and messages around the reported message.
INSERT INTO public.threads(id, post_id, kind, created_by, direct_key, created_at)
  VALUES ('b1000000-0000-4000-8000-000000000001', 'e1000000-0000-4000-8000-000000000005', 'direct', 'f1000000-0000-4000-8000-000000000004', 'f1000000-0000-4000-8000-000000000004:f1000000-0000-4000-8000-000000000002', now() - INTERVAL '1 day');
INSERT INTO public.thread_participants(thread_id, user_id, role)
VALUES
  ('b1000000-0000-4000-8000-000000000001', 'f1000000-0000-4000-8000-000000000004', 'member'),
('b1000000-0000-4000-8000-000000000001', 'f1000000-0000-4000-8000-000000000002', 'member');
INSERT INTO public.messages(id, thread_id, sender_id, body, created_at)
VALUES
  ('a1000000-0000-4000-8000-000000000001', 'b1000000-0000-4000-8000-000000000001', 'f1000000-0000-4000-8000-000000000004', 'before-1', now() - INTERVAL '20 minutes'),
('a1000000-0000-4000-8000-000000000002', 'b1000000-0000-4000-8000-000000000001', 'f1000000-0000-4000-8000-000000000002', 'before-2', now() - INTERVAL '19 minutes'),
('a1000000-0000-4000-8000-000000000003', 'b1000000-0000-4000-8000-000000000001', 'f1000000-0000-4000-8000-000000000004', 'before-3', now() - INTERVAL '18 minutes'),
('a1000000-0000-4000-8000-000000000004', 'b1000000-0000-4000-8000-000000000001', 'f1000000-0000-4000-8000-000000000002', 'before-4', now() - INTERVAL '17 minutes'),
('a1000000-0000-4000-8000-000000000005', 'b1000000-0000-4000-8000-000000000001', 'f1000000-0000-4000-8000-000000000004', 'before-5', now() - INTERVAL '16 minutes'),
('a1000000-0000-4000-8000-000000000006', 'b1000000-0000-4000-8000-000000000001', 'f1000000-0000-4000-8000-000000000002', 'before-6', now() - INTERVAL '15 minutes'),
('a1000000-0000-4000-8000-000000000007', 'b1000000-0000-4000-8000-000000000001', 'f1000000-0000-4000-8000-000000000004', 'target message', now() - INTERVAL '10 minutes'),
('a1000000-0000-4000-8000-000000000008', 'b1000000-0000-4000-8000-000000000001', 'f1000000-0000-4000-8000-000000000002', 'after-1', now() - INTERVAL '9 minutes'),
('a1000000-0000-4000-8000-000000000009', 'b1000000-0000-4000-8000-000000000001', 'f1000000-0000-4000-8000-000000000004', 'after-2', now() - INTERVAL '8 minutes'),
('a1000000-0000-4000-8000-000000000010', 'b1000000-0000-4000-8000-000000000001', 'f1000000-0000-4000-8000-000000000002', 'after-3', now() - INTERVAL '7 minutes'),
('a1000000-0000-4000-8000-000000000011', 'b1000000-0000-4000-8000-000000000001', 'f1000000-0000-4000-8000-000000000004', 'after-4', now() - INTERVAL '6 minutes'),
('a1000000-0000-4000-8000-000000000012', 'b1000000-0000-4000-8000-000000000001', 'f1000000-0000-4000-8000-000000000002', 'after-5', now() - INTERVAL '5 minutes'),
('a1000000-0000-4000-8000-000000000013', 'b1000000-0000-4000-8000-000000000001', 'f1000000-0000-4000-8000-000000000004', 'after-6', now() - INTERVAL '4 minutes');
-- Open report cycles and reports.
INSERT INTO public.report_cycles(id, post_id, message_id, opened_at, closed_at, resolution)
VALUES
  ('c1000000-0000-4000-8000-000000000001', 'e1000000-0000-4000-8000-000000000001', NULL, now() - INTERVAL '4 days', NULL, NULL),
('c1000000-0000-4000-8000-000000000002', 'e1000000-0000-4000-8000-000000000002', NULL, now() - INTERVAL '3 days', NULL, NULL),
('c1000000-0000-4000-8000-000000000003', 'e1000000-0000-4000-8000-000000000003', NULL, now() - INTERVAL '2 days', NULL, NULL),
('c1000000-0000-4000-8000-000000000004', NULL, 'a1000000-0000-4000-8000-000000000007', now() - INTERVAL '1 day', NULL, NULL),
('c1000000-0000-4000-8000-000000000005', 'e1000000-0000-4000-8000-000000000001', NULL, now() - INTERVAL '5 days', now() - INTERVAL '4 days', 'dismissed'),
('c1000000-0000-4000-8000-000000000006', 'e1000000-0000-4000-8000-000000000004', NULL, now() - INTERVAL '6 days', NULL, NULL);
INSERT INTO public.reports(id, cycle_id, reporter_id, reason_code, details, created_at)
VALUES
  ('d1000000-0000-4000-8000-000000000001', 'c1000000-0000-4000-8000-000000000001', 'f1000000-0000-4000-8000-000000000002', 'spam', 'first details', now() - INTERVAL '4 days' + INTERVAL '1 minute'),
('d1000000-0000-4000-8000-000000000002', 'c1000000-0000-4000-8000-000000000001', 'f1000000-0000-4000-8000-000000000003', 'hate', NULL, now() - INTERVAL '4 days' + INTERVAL '2 minutes'),
('d1000000-0000-4000-8000-000000000003', 'c1000000-0000-4000-8000-000000000002', 'f1000000-0000-4000-8000-000000000002', 'other', NULL, now() - INTERVAL '3 days' + INTERVAL '1 minute'),
('d1000000-0000-4000-8000-000000000004', 'c1000000-0000-4000-8000-000000000003', 'f1000000-0000-4000-8000-000000000002', 'spam', NULL, now() - INTERVAL '2 days' + INTERVAL '1 minute'),
('d1000000-0000-4000-8000-000000000005', 'c1000000-0000-4000-8000-000000000004', 'f1000000-0000-4000-8000-000000000003', 'harassment', 'message details', now() - INTERVAL '1 day' + INTERVAL '1 minute'),
('d1000000-0000-4000-8000-000000000006', 'c1000000-0000-4000-8000-000000000005', 'f1000000-0000-4000-8000-000000000002', 'spam', NULL, now() - INTERVAL '5 days' + INTERVAL '1 minute'),
('d1000000-0000-4000-8000-000000000007', 'c1000000-0000-4000-8000-000000000006', 'f1000000-0000-4000-8000-000000000005', 'spam', NULL, now() - INTERVAL '6 days' + INTERVAL '1 minute');
-- Delete the only reporter of the empty cycle; the open cycle itself remains.
DELETE FROM auth.users
WHERE id = 'f1000000-0000-4000-8000-000000000005';
-- Privileges and access control.
SELECT
  is(has_table_privilege('authenticated', 'public.moderation_allowlist', 'SELECT'),
    FALSE,
    'authenticated cannot select moderation_allowlist');
SELECT
  is(has_table_privilege('authenticated', 'public.moderation_allowlist', 'INSERT'),
    FALSE,
    'authenticated cannot insert moderation_allowlist');
SELECT
  is(has_table_privilege('anon', 'public.moderation_allowlist', 'SELECT'),
    FALSE,
    'anon cannot select moderation_allowlist');
SELECT
  is(has_function_privilege('anon', 'public.get_moderation_report_cycles(integer,text,text,text,uuid)', 'EXECUTE'),
    FALSE,
    'anon cannot execute moderation RPC');
SELECT
  is(has_function_privilege('authenticated', 'public.get_moderation_report_cycles(integer,text,text,text,uuid)', 'EXECUTE'),
    TRUE,
    'authenticated can execute moderation RPC');
SELECT
  set_config('request.jwt.claims', '', TRUE);
SELECT
  throws_ok($$ SELECT * FROM public.get_moderation_report_cycles() $$, '28000', 'not_authenticated', 'unauthenticated moderation read rejected');
SELECT
  set_config('request.jwt.claims', '{"sub":"f1000000-0000-4000-8000-000000000002"}', TRUE);
SELECT
  throws_ok($$ SELECT * FROM public.get_moderation_report_cycles() $$, 'P0001', 'moderator_access_denied', 'non-moderator denied');
INSERT INTO public.moderation_allowlist(user_id)
  VALUES ('f1000000-0000-4000-8000-000000000001');
SELECT
  set_config('request.jwt.claims', '{"sub":"f1000000-0000-4000-8000-000000000001"}', TRUE);
CREATE temp TABLE inbox AS
SELECT
  *
FROM
  public.get_moderation_report_cycles(10, NULL);
SELECT
  is((
      SELECT
        count(*)::int
      FROM
        inbox),
      4,
      'moderator sees only four eligible open cycles');
SELECT
  ok(NOT EXISTS (
      SELECT
        1
      FROM
        inbox
      WHERE
        CYCLE ->> 'cycle_id' = 'c1000000-0000-4000-8000-000000000005'), 'closed cycle omitted');
SELECT
  ok(NOT EXISTS (
      SELECT
        1
      FROM
        inbox
      WHERE
        CYCLE ->> 'cycle_id' = 'c1000000-0000-4000-8000-000000000006'), 'zero-report cycle omitted');
SELECT
  is((
      SELECT
        string_agg(CYCLE ->> 'cycle_id', ',' ORDER BY split_part(row_cursor, '|', 1)::numeric, split_part(row_cursor, '|', 2)::uuid)
      FROM
        inbox),
      'c1000000-0000-4000-8000-000000000001,c1000000-0000-4000-8000-000000000002,c1000000-0000-4000-8000-000000000003,c1000000-0000-4000-8000-000000000004',
      'cycles ordered oldest first');
-- Keyset pagination.
CREATE temp TABLE page1 AS
SELECT
  *
FROM
  public.get_moderation_report_cycles(2, NULL);
SELECT
  is((
      SELECT
        count(*)::int
      FROM
        page1),
      2,
      'first page honors limit');
SELECT
  is((
      SELECT
        string_agg(CYCLE ->> 'cycle_id', ',' ORDER BY split_part(row_cursor, '|', 1)::numeric, split_part(row_cursor, '|', 2)::uuid)
      FROM
        page1),
      'c1000000-0000-4000-8000-000000000001,c1000000-0000-4000-8000-000000000002',
      'first page is the two oldest cycles');
CREATE temp TABLE page2 AS
SELECT
  *
FROM
  public.get_moderation_report_cycles(2,(
      SELECT
        row_cursor
      FROM page1 ORDER BY split_part(row_cursor, '|', 1)::numeric DESC, split_part(row_cursor, '|', 2)::uuid DESC LIMIT 1));
SELECT
  is((
      SELECT
        count(*)::int
      FROM
        page2),
      2,
      'second page continues after cursor');
SELECT
  is((
      SELECT
        count(*)::int
      FROM
        page1 p1
        JOIN page2 p2 ON p1.cycle ->> 'cycle_id' = p2.cycle ->> 'cycle_id'),
      0,
      'pages do not overlap');
SELECT
  is((
      SELECT
        count(*)::int
      FROM (
        SELECT
          CYCLE ->> 'cycle_id'
        FROM
          page1
        UNION
        SELECT
          CYCLE ->> 'cycle_id'
        FROM
          page2) u),
      4,
      'pages cover all eligible cycles');
SELECT
  throws_ok($$ SELECT * FROM public.get_moderation_report_cycles(2, 'not-a-cursor') $$, '22023', 'invalid_cursor', 'malformed cursor rejected');
-- Post payload and privacy.
SELECT
  ok((
      SELECT
        CYCLE ->> 'target_kind' = 'post'
        AND CYCLE ->> 'target_id' = 'e1000000-0000-4000-8000-000000000001'
        AND CYCLE -> 'post' ->> 'id' = 'e1000000-0000-4000-8000-000000000001'
        AND CYCLE -> 'post' ->> 'text' = 'Reported post one'
        AND CYCLE -> 'post' ->> 'author_handle' = 'author-one'
        AND CYCLE -> 'post' ->> 'lang' = 'en'
        AND (CYCLE -> 'post' ->> 'nsfw')::boolean = FALSE
        AND CYCLE -> 'post' ->> 'area_label' = 'Area One'
        AND CYCLE -> 'post' ->> 'status' = 'open'
        AND CYCLE -> 'post' ->> 'created_at' IS NOT NULL
      FROM
        inbox
      WHERE
        CYCLE ->> 'cycle_id' = 'c1000000-0000-4000-8000-000000000001'), 'post target includes required fields');
SELECT
  ok((
      SELECT
        jsonb_array_length(CYCLE -> 'reports') = 2
        AND CYCLE -> 'reports' -> 0 ->> 'reporter_handle' = 'reporter-one'
        AND CYCLE -> 'reports' -> 0 ->> 'reason_code' = 'spam'
        AND CYCLE -> 'reports' -> 0 ->> 'details' = 'first details'
        AND CYCLE -> 'reports' -> 1 ->> 'reporter_handle' = 'reporter-two'
        AND CYCLE -> 'reports' -> 1 ->> 'details' IS NULL
      FROM
        inbox
      WHERE
        CYCLE ->> 'cycle_id' = 'c1000000-0000-4000-8000-000000000001'), 'reports include handles, reasons, details, and ordering');
SELECT
  ok(NOT EXISTS (
      SELECT
        1
      FROM
        inbox
      WHERE
        CYCLE::text ~ '"(location|longitude|latitude|reporter_id|sender_id|author_id|email)"'), 'payload omits private fields');
SELECT
  ok(NOT EXISTS (
      SELECT
        1
      FROM
        inbox
      WHERE
        position('23.7275' IN CYCLE::text) > 0
        OR position('37.9838' IN CYCLE::text) > 0),
      'payload omits exact coordinates');
SELECT
  ok((
      SELECT
        (CYCLE ->> 'report_count')::int = 2
      FROM
        inbox
      WHERE
        CYCLE ->> 'cycle_id' = 'c1000000-0000-4000-8000-000000000001'), 'report count reflects current remaining reports');
-- Message target and bounded context.
SELECT
  ok((
      SELECT
        CYCLE -> 'message' ->> 'thread_id' = 'b1000000-0000-4000-8000-000000000001'
        AND char_length(CYCLE -> 'message' ->> 'post_excerpt') = 200
        AND CYCLE -> 'message' ->> 'post_excerpt' =
      LEFT (p.text,
        200)
    FROM
      inbox,
      public.posts p
    WHERE
      inbox.cycle ->> 'cycle_id' = 'c1000000-0000-4000-8000-000000000004'
      AND p.id = 'e1000000-0000-4000-8000-000000000005'),
    'message target includes thread and truncated linked post excerpt');
SELECT
  is((
      SELECT
        jsonb_array_length(CYCLE -> 'message' -> 'messages')
      FROM
        inbox
      WHERE
        CYCLE ->> 'cycle_id' = 'c1000000-0000-4000-8000-000000000004'), 11, 'message context capped at eleven rows');
SELECT
  ok((
      SELECT
        (CYCLE -> 'message' -> 'messages' -> 0 ->> 'body') = 'before-2'
        AND (CYCLE -> 'message' -> 'messages' -> 10 ->> 'body') = 'after-5'
        AND NOT EXISTS (
          SELECT
            1
          FROM
            jsonb_array_elements(CYCLE -> 'message' -> 'messages') m
          WHERE
            m ->> 'body' IN ('before-1', 'after-6'))
        FROM
          inbox
        WHERE
          CYCLE ->> 'cycle_id' = 'c1000000-0000-4000-8000-000000000004'), 'context keeps nearest five on each side');
SELECT
  ok((
      SELECT
        (CYCLE -> 'message' -> 'messages' -> 5 ->> 'body') = 'target message'
        AND (CYCLE -> 'message' -> 'messages' -> 5 ->> 'is_reported')::boolean = TRUE
        AND (
          SELECT
            count(*)::int
          FROM
            jsonb_array_elements(CYCLE -> 'message' -> 'messages') m
          WHERE (m ->> 'is_reported')::boolean) = 1
      FROM
        inbox
      WHERE
        CYCLE ->> 'cycle_id' = 'c1000000-0000-4000-8000-000000000004'), 'target message is included once and marked reported');
SELECT
  ok((
      SELECT
        bool_and(m ? 'id'
          AND m ? 'body'
          AND m ? 'sender_handle'
          AND m ? 'created_at'
          AND m ? 'is_reported'
          AND m ->> 'sender_handle' IS NOT NULL)
      FROM
        inbox,
        jsonb_array_elements(CYCLE -> 'message' -> 'messages') m
      WHERE
        inbox.cycle ->> 'cycle_id' = 'c1000000-0000-4000-8000-000000000004'), 'context messages include body, sender handle, timestamp, and flag');
SELECT
  ok((
      SELECT
        (CYCLE ->> 'report_count')::int = 1
        AND CYCLE -> 'reports' -> 0 ->> 'reporter_handle' = 'reporter-two'
        AND CYCLE -> 'reports' -> 0 ->> 'reason_code' = 'harassment'
        AND CYCLE -> 'reports' -> 0 ->> 'details' = 'message details'
      FROM
        inbox
      WHERE
        CYCLE ->> 'cycle_id' = 'c1000000-0000-4000-8000-000000000004'), 'message report includes handle, reason, and details');
-- Deleting the linked post clears the excerpt without dropping the message cycle.
DELETE FROM public.posts
WHERE id = 'e1000000-0000-4000-8000-000000000005';
CREATE temp TABLE after_delete AS
SELECT
  *
FROM
  public.get_moderation_report_cycles(10, NULL);
SELECT
  ok((
      SELECT
        CYCLE -> 'message' ->> 'post_excerpt' IS NULL
      FROM
        after_delete
      WHERE
        CYCLE ->> 'cycle_id' = 'c1000000-0000-4000-8000-000000000004'), 'deleted linked post yields null excerpt');
-- Revocation applies on the next request.
DELETE FROM public.moderation_allowlist
WHERE user_id = 'f1000000-0000-4000-8000-000000000001';
SELECT
  throws_ok($$ SELECT * FROM public.get_moderation_report_cycles() $$, 'P0001', 'moderator_access_denied', 'revoked moderator denied');
SELECT
  *
FROM
  finish();
ROLLBACK;
