-- Committed dblink integration fixture: two sessions need visibility of the same messages.
CREATE EXTENSION IF NOT EXISTS dblink;

SELECT
  plan(14);

DELETE FROM public.moderation_actions
WHERE message_id IN ('a6000000-0000-4000-8000-000000000001', 'a6000000-0000-4000-8000-000000000002', 'a6000000-0000-4000-8000-000000000003');

DELETE FROM public.report_cycles
WHERE message_id IN ('a6000000-0000-4000-8000-000000000001', 'a6000000-0000-4000-8000-000000000002', 'a6000000-0000-4000-8000-000000000003');

DELETE FROM public.moderation_allowlist
WHERE user_id = 'f6000000-0000-4000-8000-000000000001';

DELETE FROM auth.users
WHERE id IN ('f6000000-0000-4000-8000-000000000001', 'f6000000-0000-4000-8000-000000000002', 'f6000000-0000-4000-8000-000000000003');

INSERT INTO auth.users(id, instance_id, aud, role, email, created_at, updated_at)
VALUES
  ('f6000000-0000-4000-8000-000000000001', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'mrace-mod@example.com', now(), now()),
('f6000000-0000-4000-8000-000000000002', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'mrace-author@example.com', now(), now()),
('f6000000-0000-4000-8000-000000000003', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'mrace-reporter@example.com', now(), now());

INSERT INTO public.threads(id, kind, created_by, direct_key, created_at)
  VALUES ('b6000000-0000-4000-8000-000000000001', 'direct', 'f6000000-0000-4000-8000-000000000002', 'f6000000-0000-4000-8000-000000000002:f6000000-0000-4000-8000-000000000003', now() - INTERVAL '1 hour');

INSERT INTO public.thread_participants(thread_id, user_id, role)
VALUES
  ('b6000000-0000-4000-8000-000000000001', 'f6000000-0000-4000-8000-000000000002', 'member'),
('b6000000-0000-4000-8000-000000000001', 'f6000000-0000-4000-8000-000000000003', 'member');

INSERT INTO public.messages(id, thread_id, sender_id, body, created_at)
VALUES
  ('a6000000-0000-4000-8000-000000000001', 'b6000000-0000-4000-8000-000000000001', 'f6000000-0000-4000-8000-000000000002', 'race msg 1', now() - INTERVAL '30 minutes'),
('a6000000-0000-4000-8000-000000000002', 'b6000000-0000-4000-8000-000000000001', 'f6000000-0000-4000-8000-000000000002', 'race msg 2', now() - INTERVAL '20 minutes'),
('a6000000-0000-4000-8000-000000000003', 'b6000000-0000-4000-8000-000000000001', 'f6000000-0000-4000-8000-000000000002', 'race msg 3', now() - INTERVAL '10 minutes');

INSERT INTO public.report_cycles(id, message_id, opened_at)
VALUES
  ('c6000000-0000-4000-8000-000000000001', 'a6000000-0000-4000-8000-000000000001', now() - INTERVAL '30 minutes'),
('c6000000-0000-4000-8000-000000000002', 'a6000000-0000-4000-8000-000000000002', now() - INTERVAL '20 minutes'),
('c6000000-0000-4000-8000-000000000003', 'a6000000-0000-4000-8000-000000000003', now() - INTERVAL '10 minutes');

INSERT INTO public.reports(cycle_id, reporter_id, reason_code, details)
VALUES
  ('c6000000-0000-4000-8000-000000000001', 'f6000000-0000-4000-8000-000000000003', 'spam', 'existing 1'),
('c6000000-0000-4000-8000-000000000002', 'f6000000-0000-4000-8000-000000000003', 'spam', 'existing 2');

INSERT INTO public.moderation_allowlist(user_id)
  VALUES ('f6000000-0000-4000-8000-000000000001');

SELECT
  dblink_connect('m_a1', 'host=db port=5432 dbname=postgres user=postgres password=postgres');

SELECT
  dblink_connect('m_b1', 'host=db port=5432 dbname=postgres user=postgres password=postgres');

SELECT
  dblink_connect('m_a2', 'host=db port=5432 dbname=postgres user=postgres password=postgres');

SELECT
  dblink_connect('m_b2', 'host=db port=5432 dbname=postgres user=postgres password=postgres');

SELECT
  dblink_connect('m_a3', 'host=db port=5432 dbname=postgres user=postgres password=postgres');

SELECT
  dblink_connect('m_b3', 'host=db port=5432 dbname=postgres user=postgres password=postgres');

-- Scenario 1: resolver holds message lock first; reporter waits and creates fresh cycle.
SELECT
  dblink_exec('m_a1', 'BEGIN');

SELECT
  dblink_exec('m_a1', $cmd$ SET LOCAL request.jwt.claims = '{"sub":"f6000000-0000-4000-8000-000000000001"}' $cmd$);

SELECT
  *
FROM
  dblink('m_a1', $cmd$
    SELECT
      public.moderator_resolve_report_cycle('c6000000-0000-4000-8000-000000000001', 'dismissed') $cmd$) AS t(x text);

SELECT
  dblink_exec('m_b1', $cmd$ SET request.jwt.claims = '{"sub":"f6000000-0000-4000-8000-000000000003"}' $cmd$);

SELECT
  dblink_send_query('m_b1', $cmd$
    SELECT
      public.report_message('a6000000-0000-4000-8000-000000000001', 'spam', NULL) $cmd$);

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
        AND query ILIKE '%report_message%'),
      'message reporter waits on message lock while resolver holds it');

SELECT
  dblink_exec('m_a1', 'COMMIT');

SELECT
  count(*)
FROM
  dblink_get_result('m_b1') AS t(x text);

SELECT
  count(*)
FROM
  dblink_get_result('m_b1') AS t(x text);

SELECT
  ok((
      SELECT
        closed_at IS NOT NULL
        AND resolution = 'dismissed'
      FROM
        public.report_cycles
      WHERE
        id = 'c6000000-0000-4000-8000-000000000001'), 'message resolver closed original cycle');

SELECT
  is((
      SELECT
        count(*)::int
      FROM
        public.reports
      WHERE
        cycle_id = 'c6000000-0000-4000-8000-000000000001'), 1, 'raced message report not inserted into closed cycle');

SELECT
  ok((
      SELECT
        count(*) = 2
        AND count(*) FILTER (WHERE closed_at IS NULL) = 1
      FROM
        public.report_cycles
      WHERE
        message_id = 'a6000000-0000-4000-8000-000000000001'), 'message waiter created fresh open cycle');

SELECT
  is((
      SELECT
        count(*)::int
      FROM
        public.reports r
        JOIN public.report_cycles rc ON rc.id = r.cycle_id
      WHERE
        rc.message_id = 'a6000000-0000-4000-8000-000000000001'
        AND rc.closed_at IS NULL),
      1,
      'raced message report belongs to fresh cycle');

-- Scenario 2: hide holds message lock first; waiting report rejects after state revalidation.
SELECT
  dblink_exec('m_a2', 'BEGIN');

SELECT
  dblink_exec('m_a2', $cmd$ SET LOCAL request.jwt.claims = '{"sub":"f6000000-0000-4000-8000-000000000001"}' $cmd$);

SELECT
  *
FROM
  dblink('m_a2', $cmd$
    SELECT
      public.moderator_set_message_hidden('a6000000-0000-4000-8000-000000000002', TRUE) $cmd$) AS t(x text);

SELECT
  dblink_exec('m_b2', $cmd$ SET request.jwt.claims = '{"sub":"f6000000-0000-4000-8000-000000000003"}' $cmd$);

SELECT
  dblink_send_query('m_b2', $cmd$
    SELECT
      public.report_message('a6000000-0000-4000-8000-000000000002', 'spam', NULL) $cmd$);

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
        AND query ILIKE '%report_message%'),
      'message reporter waits on message lock while hide holds it');

SELECT
  dblink_exec('m_a2', 'COMMIT');

DO $$
BEGIN
  PERFORM
    1
  FROM
    dblink_get_result('m_b2') AS t(x text);
  PERFORM
    1
  FROM
    dblink_get_result('m_b2') AS t(x text);
  PERFORM
    set_config('test.message_race_error', '', FALSE);
EXCEPTION
  WHEN OTHERS THEN
    PERFORM
      set_config('test.message_race_error', SQLERRM, FALSE);
END
$$;

SELECT
  ok(current_setting('test.message_race_error')
    ILIKE '%message_unavailable%',
    'waiting report fails on hidden message after lock release');

SELECT
  ok(EXISTS (
      SELECT
        1
      FROM
        public.message_moderation_state
      WHERE
        message_id = 'a6000000-0000-4000-8000-000000000002'), 'hidden message state persists after race');

SELECT
  ok((
      SELECT
        count(*) = 1
        AND count(*) FILTER (WHERE closed_at IS NULL) = 1
      FROM
        public.report_cycles
      WHERE
        message_id = 'a6000000-0000-4000-8000-000000000002'), 'hidden message cycle unchanged by rejected report');

SELECT
  is((
      SELECT
        count(*)::int
      FROM
        public.reports r
        JOIN public.report_cycles rc ON rc.id = r.cycle_id
      WHERE
        rc.message_id = 'a6000000-0000-4000-8000-000000000002'), 1, 'no report added to hidden message cycle');

-- Scenario 3: reporter holds message lock first; resolver waits and closes cycle containing report.
SELECT
  dblink_exec('m_b3', 'BEGIN');

SELECT
  dblink_exec('m_b3', $cmd$ SET LOCAL request.jwt.claims = '{"sub":"f6000000-0000-4000-8000-000000000003"}' $cmd$);

SELECT
  *
FROM
  dblink('m_b3', $cmd$
    SELECT
      public.report_message('a6000000-0000-4000-8000-000000000003', 'spam', NULL) $cmd$) AS t(x text);

SELECT
  dblink_exec('m_a3', $cmd$ SET request.jwt.claims = '{"sub":"f6000000-0000-4000-8000-000000000001"}' $cmd$);

SELECT
  dblink_send_query('m_a3', $cmd$
    SELECT
      public.moderator_resolve_report_cycle('c6000000-0000-4000-8000-000000000003', 'dismissed') $cmd$);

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
      'message resolver waits on message lock while reporter holds it');

SELECT
  dblink_exec('m_b3', 'COMMIT');

SELECT
  count(*)
FROM
  dblink_get_result('m_a3') AS t(x text);

SELECT
  count(*)
FROM
  dblink_get_result('m_a3') AS t(x text);

SELECT
  ok((
      SELECT
        closed_at IS NOT NULL
        AND resolution = 'dismissed'
      FROM
        public.report_cycles
      WHERE
        id = 'c6000000-0000-4000-8000-000000000003'), 'message resolver closed cycle after waiting reporter');

SELECT
  is((
      SELECT
        count(*)::int
      FROM
        public.reports
      WHERE
        cycle_id = 'c6000000-0000-4000-8000-000000000003'), 1, 'waiting reporter report remains in closed message cycle');

SELECT
  is((
      SELECT
        count(*)::int
      FROM
        public.report_cycles
      WHERE
        message_id = 'a6000000-0000-4000-8000-000000000003'), 1, 'no fresh message cycle when reporter committed first');

-- Cleanup.
SELECT
  dblink_disconnect('m_a1');

SELECT
  dblink_disconnect('m_b1');

SELECT
  dblink_disconnect('m_a2');

SELECT
  dblink_disconnect('m_b2');

SELECT
  dblink_disconnect('m_a3');

SELECT
  dblink_disconnect('m_b3');

DELETE FROM public.moderation_actions
WHERE message_id IN ('a6000000-0000-4000-8000-000000000001', 'a6000000-0000-4000-8000-000000000002', 'a6000000-0000-4000-8000-000000000003');

DELETE FROM public.message_moderation_state
WHERE message_id IN ('a6000000-0000-4000-8000-000000000001', 'a6000000-0000-4000-8000-000000000002', 'a6000000-0000-4000-8000-000000000003');

DELETE FROM public.report_cycles
WHERE message_id IN ('a6000000-0000-4000-8000-000000000001', 'a6000000-0000-4000-8000-000000000002', 'a6000000-0000-4000-8000-000000000003');

DELETE FROM public.moderation_allowlist
WHERE user_id = 'f6000000-0000-4000-8000-000000000001';

DELETE FROM auth.users
WHERE id IN ('f6000000-0000-4000-8000-000000000001', 'f6000000-0000-4000-8000-000000000002', 'f6000000-0000-4000-8000-000000000003');

SELECT
  *
FROM
  finish();
