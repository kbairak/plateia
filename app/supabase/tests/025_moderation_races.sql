-- Committed dblink integration fixture: two sessions need visibility of the same rows.
CREATE EXTENSION IF NOT EXISTS dblink;

SELECT
  plan(9);

-- Clean any previous interrupted run.
DELETE FROM public.moderation_actions
WHERE post_id IN ('e4000000-0000-4000-8000-000000000001', 'e4000000-0000-4000-8000-000000000002');

DELETE FROM public.posts
WHERE id IN ('e4000000-0000-4000-8000-000000000001', 'e4000000-0000-4000-8000-000000000002');

DELETE FROM public.moderation_allowlist
WHERE user_id = 'f4000000-0000-4000-8000-000000000001';

DELETE FROM auth.users
WHERE id IN ('f4000000-0000-4000-8000-000000000001', 'f4000000-0000-4000-8000-000000000002', 'f4000000-0000-4000-8000-000000000003', 'f4000000-0000-4000-8000-000000000004');

-- Committed fixture users/posts/cycles.
INSERT INTO auth.users(id, instance_id, aud, role, email, created_at, updated_at)
VALUES
  ('f4000000-0000-4000-8000-000000000001', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'race-mod@example.com', now(), now()),
('f4000000-0000-4000-8000-000000000002', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'race-author@example.com', now(), now()),
('f4000000-0000-4000-8000-000000000003', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'race-reporter@example.com', now(), now()),
('f4000000-0000-4000-8000-000000000004', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'race-reporter2@example.com', now(), now());

INSERT INTO public.posts(id, author_id, text, lang, nsfw, is_remote, status, expires_at, created_at)
VALUES
  ('e4000000-0000-4000-8000-000000000001', 'f4000000-0000-4000-8000-000000000002', 'Race post one', 'en', FALSE, TRUE, 'open', now() + INTERVAL '5 days', now() - INTERVAL '1 day'),
('e4000000-0000-4000-8000-000000000002', 'f4000000-0000-4000-8000-000000000002', 'Race post two', 'en', FALSE, TRUE, 'open', now() + INTERVAL '5 days', now() - INTERVAL '1 day');

INSERT INTO public.report_cycles(id, post_id, opened_at)
VALUES
  ('c4000000-0000-4000-8000-000000000001', 'e4000000-0000-4000-8000-000000000001', now() - INTERVAL '2 hours'),
('c4000000-0000-4000-8000-000000000002', 'e4000000-0000-4000-8000-000000000002', now() - INTERVAL '2 hours');

INSERT INTO public.reports(cycle_id, reporter_id, reason_code, details)
VALUES
  ('c4000000-0000-4000-8000-000000000001', 'f4000000-0000-4000-8000-000000000003', 'spam', 'existing report 1'),
('c4000000-0000-4000-8000-000000000002', 'f4000000-0000-4000-8000-000000000003', 'spam', 'existing report 2');

INSERT INTO public.moderation_allowlist(user_id)
  VALUES ('f4000000-0000-4000-8000-000000000001');

SELECT
  dblink_connect('race_a', 'host=db port=5432 dbname=postgres user=postgres password=postgres');

SELECT
  dblink_connect('race_b', 'host=db port=5432 dbname=postgres user=postgres password=postgres');

-- Scenario 1: resolver holds target lock first; reporter waits and then creates a fresh cycle.
SELECT
  dblink_exec('race_a', 'BEGIN');

SELECT
  dblink_exec('race_a', $cmd$ SET LOCAL request.jwt.claims = '{"sub":"f4000000-0000-4000-8000-000000000001"}' $cmd$);

SELECT
  *
FROM
  dblink('race_a', $cmd$
    SELECT
      public.moderator_resolve_report_cycle('c4000000-0000-4000-8000-000000000001', 'dismissed') $cmd$) AS t(x text);

SELECT
  dblink_exec('race_b', $cmd$ SET request.jwt.claims = '{"sub":"f4000000-0000-4000-8000-000000000003"}' $cmd$);

SELECT
  dblink_send_query('race_b', $cmd$
    SELECT
      public.report_post('e4000000-0000-4000-8000-000000000001', 'spam', NULL) $cmd$);

SELECT
  pg_sleep(0.3);

SELECT
  ok(EXISTS (
      SELECT
        1
      FROM
        pg_stat_activity
      WHERE
        state = 'active'
        AND wait_event_type = 'Lock'
        AND query ILIKE '%report_post%'),
      'reporter waits on target lock while resolver holds it');

SELECT
  dblink_exec('race_a', 'COMMIT');

SELECT
  count(*)
FROM
  dblink_get_result('race_b') AS t(x text);

SELECT
  count(*)
FROM
  dblink_get_result('race_b') AS t(x text);

SELECT
  ok((
      SELECT
        closed_at IS NOT NULL
        AND resolution = 'dismissed'
      FROM
        public.report_cycles
      WHERE
        id = 'c4000000-0000-4000-8000-000000000001'), 'resolver closed original cycle');

SELECT
  is((
      SELECT
        count(*)::int
      FROM
        public.reports
      WHERE
        cycle_id = 'c4000000-0000-4000-8000-000000000001'), 1, 'raced report not inserted into closed cycle');

SELECT
  ok((
      SELECT
        count(*) = 2
        AND count(*) FILTER (WHERE closed_at IS NULL) = 1
      FROM
        public.report_cycles
      WHERE
        post_id = 'e4000000-0000-4000-8000-000000000001'), 'waiter created a fresh open cycle after resolution');

SELECT
  is((
      SELECT
        count(*)::int
      FROM
        public.reports r
        JOIN public.report_cycles rc ON rc.id = r.cycle_id
      WHERE
        rc.post_id = 'e4000000-0000-4000-8000-000000000001'
        AND rc.closed_at IS NULL),
      1,
      'raced report belongs to fresh open cycle');

-- Scenario 2: reporter holds target lock first; resolver waits and closes a cycle containing the report.
SELECT
  dblink_exec('race_b', 'BEGIN');

SELECT
  dblink_exec('race_b', $cmd$ SET LOCAL request.jwt.claims = '{"sub":"f4000000-0000-4000-8000-000000000004"}' $cmd$);

SELECT
  *
FROM
  dblink('race_b', $cmd$
    SELECT
      public.report_post('e4000000-0000-4000-8000-000000000002', 'spam', NULL) $cmd$) AS t(x text);

SELECT
  dblink_exec('race_a', $cmd$ SET request.jwt.claims = '{"sub":"f4000000-0000-4000-8000-000000000001"}' $cmd$);

SELECT
  dblink_send_query('race_a', $cmd$
    SELECT
      public.moderator_resolve_report_cycle('c4000000-0000-4000-8000-000000000002', 'dismissed') $cmd$);

SELECT
  pg_sleep(0.3);

SELECT
  ok(EXISTS (
      SELECT
        1
      FROM
        pg_stat_activity
      WHERE
        state = 'active'
        AND wait_event_type = 'Lock'
        AND query ILIKE '%moderator_resolve_report_cycle%'),
      'resolver waits on target lock while reporter holds it');

SELECT
  dblink_exec('race_b', 'COMMIT');

SELECT
  count(*)
FROM
  dblink_get_result('race_a') AS t(x text);

SELECT
  count(*)
FROM
  dblink_get_result('race_a') AS t(x text);

SELECT
  ok((
      SELECT
        closed_at IS NOT NULL
        AND resolution = 'dismissed'
      FROM
        public.report_cycles
      WHERE
        id = 'c4000000-0000-4000-8000-000000000002'), 'resolver closed cycle after waiting reporter');

SELECT
  is((
      SELECT
        count(*)::int
      FROM
        public.reports
      WHERE
        cycle_id = 'c4000000-0000-4000-8000-000000000002'), 2, 'report committed before resolution remains in closed cycle');

SELECT
  is((
      SELECT
        count(*)::int
      FROM
        public.report_cycles
      WHERE
        post_id = 'e4000000-0000-4000-8000-000000000002'), 1, 'no fresh cycle created when reporter committed first');

-- Cleanup committed fixture and connections.
SELECT
  dblink_disconnect('race_a');

SELECT
  dblink_disconnect('race_b');

DELETE FROM public.moderation_actions
WHERE post_id IN ('e4000000-0000-4000-8000-000000000001', 'e4000000-0000-4000-8000-000000000002');

DELETE FROM public.posts
WHERE id IN ('e4000000-0000-4000-8000-000000000001', 'e4000000-0000-4000-8000-000000000002');

DELETE FROM public.moderation_allowlist
WHERE user_id = 'f4000000-0000-4000-8000-000000000001';

DELETE FROM auth.users
WHERE id IN ('f4000000-0000-4000-8000-000000000001', 'f4000000-0000-4000-8000-000000000002', 'f4000000-0000-4000-8000-000000000003', 'f4000000-0000-4000-8000-000000000004');

SELECT
  *
FROM
  finish();
