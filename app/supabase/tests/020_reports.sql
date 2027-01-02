BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SET local search_path = extensions, public;
SELECT
  plan(33);
INSERT INTO auth.users(id, instance_id, aud, role, email, created_at, updated_at)
VALUES
  ('33333333-3333-3333-3333-333333333333', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'report-b@example.com', now(), now()),
('44444444-4444-4444-4444-444444444444', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'report-c@example.com', now(), now());
INSERT INTO public.profiles(id, handle, languages)
VALUES
  ('33333333-3333-3333-3333-333333333333', 'babs', ARRAY['en']),
('44444444-4444-4444-4444-444444444444', 'cora', ARRAY['en']);
SELECT
  set_config('request.jwt.claims', '{"sub":"22222222-2222-2222-2222-222222222222"}', TRUE);
SELECT
  is(has_table_privilege('authenticated', 'public.report_cycles', 'SELECT'),
    FALSE,
    'authenticated cannot read report_cycles directly');
SELECT
  is(has_table_privilege('authenticated', 'public.reports', 'SELECT'),
    FALSE,
    'authenticated cannot read reports directly');
SELECT
  is(has_function_privilege('anon', 'public.report_post(uuid,text,text)', 'EXECUTE'),
    FALSE,
    'anon cannot execute report_post');
SELECT
  is(has_function_privilege('authenticated', 'public.report_post(uuid,text,text)', 'EXECUTE'),
    TRUE,
    'authenticated can execute report_post');
SELECT
  is(has_function_privilege('authenticated', 'public.report_message(uuid,text,text)', 'EXECUTE'),
    TRUE,
    'authenticated can execute report_message');
-- Post report guards and cycles -----------------------------------------------
CREATE temp TABLE target AS
SELECT
  p.id
FROM
  public.posts p
WHERE
  p.author_id = '11111111-1111-1111-1111-111111111111'
  AND p.status = 'open'
  AND p.expires_at > now()
  AND p.nsfw = FALSE
ORDER BY
  p.created_at,
  p.id
LIMIT 1;
CREATE temp TABLE nsfw_post AS
SELECT
  p.id
FROM
  public.posts p
WHERE
  p.author_id = '11111111-1111-1111-1111-111111111111'
  AND p.status = 'open'
  AND p.expires_at > now()
  AND p.nsfw = TRUE
LIMIT 1;
CREATE temp TABLE expired_post AS
SELECT
  p.id
FROM
  public.posts p
WHERE
  p.author_id = '11111111-1111-1111-1111-111111111111'
  AND p.expires_at <= now()
LIMIT 1;
CREATE temp TABLE own_post AS
SELECT
  public.create_post('viewer own report target', 3600, FALSE, 'en', TRUE, NULL, NULL, NULL) AS id;
SELECT
  set_config('request.jwt.claims', '', TRUE);
SELECT
  throws_ok($$ SELECT public.report_post((SELECT id FROM target), 'spam', NULL); $$, '28000', 'not_authenticated', 'unauthenticated report_post rejected');
SELECT
  set_config('request.jwt.claims', '{"sub":"22222222-2222-2222-2222-222222222222"}', TRUE);
SELECT
  throws_ok(format('select public.report_post(%L, %L, NULL)',(
        SELECT
          id
        FROM target), 'bogus'), '22023', 'invalid_reason', 'invalid reason rejected');
SELECT
  throws_ok(format('select public.report_post(%L, %L, %L)',(
        SELECT
          id
        FROM target), 'spam', repeat('x', 501)), '22023', 'invalid_details', 'details over 500 chars rejected');
SELECT
  throws_ok(format('select public.report_post(%L, %L, NULL)',(
        SELECT
          id
        FROM own_post), 'spam'), 'P0001', 'post_unavailable', 'own post report rejected');
SELECT
  throws_ok(format('select public.report_post(%L, %L, NULL)',(
        SELECT
          id
        FROM expired_post), 'spam'), 'P0001', 'post_unavailable', 'expired post report rejected');
SELECT
  public.block_user('11111111-1111-1111-1111-111111111111');
SELECT
  throws_ok(format('select public.report_post(%L, %L, NULL)',(
        SELECT
          id
        FROM target), 'spam'), 'P0001', 'post_unavailable', 'blocked author post report rejected');
SELECT
  public.unblock_user('11111111-1111-1111-1111-111111111111');
SELECT
  lives_ok(format('select public.report_post(%L, %L, %L)',(
        SELECT
          id
        FROM target), 'spam', '  hello  '), 'valid post report succeeds');
SELECT
  ok((
      SELECT
        count(*) = 1
      FROM
        public.report_cycles rc
      WHERE
        rc.post_id =(
          SELECT
            id
          FROM
            target)
          AND rc.closed_at IS NULL)
        AND (
          SELECT
            count(*) = 1
            AND bool_and(reason_code = 'spam'
              AND details = 'hello')
          FROM
            public.reports r
            JOIN public.report_cycles rc ON rc.id = r.cycle_id
          WHERE
            rc.post_id =(
              SELECT
                id
              FROM
                target)
              AND r.reporter_id = '22222222-2222-2222-2222-222222222222'),
            'open cycle and normalized report stored');
SELECT
  lives_ok(format('select public.report_post(%L, %L, %L)',(
        SELECT
          id
        FROM target), 'harassment', 'different'), 'duplicate same-cycle report succeeds');
SELECT
  ok((
      SELECT
        count(*) = 1
        AND bool_and(reason_code = 'spam'
          AND details = 'hello')
      FROM
        public.reports r
        JOIN public.report_cycles rc ON rc.id = r.cycle_id
      WHERE
        rc.post_id =(
          SELECT
            id
          FROM
            target)
          AND r.reporter_id = '22222222-2222-2222-2222-222222222222'),
        'duplicate leaves original reason and details unchanged');
SELECT
  set_config('request.jwt.claims', '{"sub":"33333333-3333-3333-3333-333333333333"}', TRUE);
SELECT
  lives_ok(format('select public.report_post(%L, %L, NULL)',(
        SELECT
          id
        FROM target), 'other'), 'second reporter report succeeds');
SELECT
  ok((
      SELECT
        count(*) = 1
      FROM
        public.report_cycles rc
      WHERE
        rc.post_id =(
          SELECT
            id
          FROM
            target)
          AND rc.closed_at IS NULL)
        AND (
          SELECT
            count(*) = 2
          FROM
            public.reports r
            JOIN public.report_cycles rc ON rc.id = r.cycle_id
          WHERE
            rc.post_id =(
              SELECT
                id
              FROM
                target)),
            'second reporter joins same open cycle');
SELECT
  set_config('request.jwt.claims', '{"sub":"22222222-2222-2222-2222-222222222222"}', TRUE);
SELECT
  throws_ok(format('select public.report_post(%L, %L, NULL)',(
        SELECT
          id
        FROM nsfw_post), 'sexual_content'), '22023', 'invalid_reason', 'sexual_content rejected on marked NSFW post');
SELECT
  lives_ok(format('select public.report_post(%L, %L, NULL)',(
        SELECT
          id
        FROM nsfw_post), 'spam'), 'other reason allowed on marked NSFW post');
-- Close cycle manually, then same reporter creates a new cycle.
UPDATE
  public.report_cycles
SET
  closed_at = now(),
  resolution = 'dismissed'
WHERE
  post_id =(
    SELECT
      id
    FROM
      target)
  AND closed_at IS NULL;
SELECT
  lives_ok(format('select public.report_post(%L, %L, NULL)',(
        SELECT
          id
        FROM target), 'hate'), 'report after cycle close succeeds');
SELECT
  ok((
      SELECT
        count(*) = 2
      FROM
        public.report_cycles rc
      WHERE
        rc.post_id =(
          SELECT
            id
          FROM
            target))
        AND (
          SELECT
            count(*) = 1
          FROM
            public.reports r
            JOIN public.report_cycles rc ON rc.id = r.cycle_id
          WHERE
            rc.post_id =(
              SELECT
                id
              FROM
                target)
              AND rc.closed_at IS NULL
              AND r.reporter_id = '22222222-2222-2222-2222-222222222222'),
            'closed cycle allows later report by same reporter in new cycle');
SELECT
  throws_ok(format('insert into public.report_cycles(post_id) values (%L)',(
        SELECT
          id
        FROM target)), '23505', NULL, 'only one open cycle per post target');
-- Message report setup: direct chat plus group with a voluntarily-left member.
SELECT
  set_config('request.jwt.claims', '{"sub":"22222222-2222-2222-2222-222222222222"}', TRUE);
SELECT
  public.swipe_post((
    SELECT
      id
    FROM target), 'interested');
CREATE temp TABLE direct AS
SELECT
  public.start_chat((
    SELECT
      id
    FROM target)) AS id;
GRANT SELECT ON direct TO authenticated;
INSERT INTO public.messages(thread_id, sender_id, body)
  VALUES ((
      SELECT
        id
      FROM
        direct),
      '22222222-2222-2222-2222-222222222222',
      'viewer owns this');
INSERT INTO public.messages(thread_id, sender_id, body)
  VALUES ((
      SELECT
        id
      FROM
        direct),
      '11111111-1111-1111-1111-111111111111',
      'author report target 1');
INSERT INTO public.messages(thread_id, sender_id, body)
  VALUES ((
      SELECT
        id
      FROM
        direct),
      '11111111-1111-1111-1111-111111111111',
      'author report target 2');
CREATE temp TABLE direct_author_msg AS
SELECT
  m.id
FROM
  public.messages m
WHERE
  m.thread_id =(
    SELECT
      id
    FROM
      direct)
  AND m.body = 'author report target 1';
CREATE temp TABLE direct_author_msg2 AS
SELECT
  m.id
FROM
  public.messages m
WHERE
  m.thread_id =(
    SELECT
      id
    FROM
      direct)
  AND m.body = 'author report target 2';
CREATE temp TABLE direct_viewer_msg AS
SELECT
  m.id
FROM
  public.messages m
WHERE
  m.thread_id =(
    SELECT
      id
    FROM
      direct)
  AND m.body = 'viewer owns this';
SELECT
  throws_ok(format('select public.report_message(%L, %L, NULL)',(
        SELECT
          id
        FROM direct_viewer_msg), 'spam'), 'P0001', 'message_unavailable', 'own message report rejected');
SELECT
  set_config('request.jwt.claims', '{"sub":"33333333-3333-3333-3333-333333333333"}', TRUE);
SELECT
  throws_ok(format('select public.report_message(%L, %L, NULL)',(
        SELECT
          id
        FROM direct_author_msg), 'spam'), 'P0001', 'message_unavailable', 'non-participant message report rejected');
SELECT
  set_config('request.jwt.claims', '{"sub":"22222222-2222-2222-2222-222222222222"}', TRUE);
SELECT
  lives_ok(format('select public.report_message(%L, %L, %L)',(
        SELECT
          id
        FROM direct_author_msg), 'harassment', '  msg details  '), 'participant reports visible message');
SELECT
  ok((
      SELECT
        count(*) = 1
        AND bool_and(r.reason_code = 'harassment'
          AND r.details = 'msg details')
      FROM
        public.reports r
        JOIN public.report_cycles rc ON rc.id = r.cycle_id
      WHERE
        rc.message_id =(
          SELECT
            id
          FROM
            direct_author_msg)
          AND r.reporter_id = '22222222-2222-2222-2222-222222222222'),
        'message report cycle and normalized details stored');
SELECT
  lives_ok(format('select public.report_message(%L, %L, NULL)',(
        SELECT
          id
        FROM direct_author_msg), 'hate'), 'duplicate message report succeeds');
SELECT
  ok((
      SELECT
        count(*) = 1
        AND bool_and(r.reason_code = 'harassment'
          AND r.details = 'msg details')
      FROM
        public.reports r
        JOIN public.report_cycles rc ON rc.id = r.cycle_id
      WHERE
        rc.message_id =(
          SELECT
            id
          FROM
            direct_author_msg)
          AND r.reporter_id = '22222222-2222-2222-2222-222222222222'),
        'duplicate message report preserves original row');
SELECT
  set_config('request.jwt.claims', '{"sub":"11111111-1111-1111-1111-111111111111"}', TRUE);
SELECT
  public.close_thread((
    SELECT
      id
    FROM direct));
SELECT
  set_config('request.jwt.claims', '{"sub":"22222222-2222-2222-2222-222222222222"}', TRUE);
SELECT
  lives_ok(format('select public.report_message(%L, %L, NULL)',(
        SELECT
          id
        FROM direct_author_msg2), 'spam'), 'closed chat message remains reportable');
-- Group left frozen message visibility.
SELECT
  set_config('request.jwt.claims', '{"sub":"11111111-1111-1111-1111-111111111111"}', TRUE);
CREATE temp TABLE grp AS
SELECT
  public.sync_post_group_members((
    SELECT
      id
    FROM target), ARRAY['22222222-2222-2222-2222-222222222222']::uuid[]) AS id;
INSERT INTO public.messages(thread_id, sender_id, body, created_at)
  VALUES ((
      SELECT
        id
      FROM
        grp),
      '11111111-1111-1111-1111-111111111111',
      'group before leave',
      now() - INTERVAL '2 minutes');
INSERT INTO public.messages(thread_id, sender_id, body, created_at)
  VALUES ((
      SELECT
        id
      FROM
        grp),
      '11111111-1111-1111-1111-111111111111',
      'group after leave',
      now() + INTERVAL '1 minute');
CREATE temp TABLE grp_before AS
SELECT
  m.id
FROM
  public.messages m
WHERE
  m.thread_id =(
    SELECT
      id
    FROM
      grp)
  AND m.body = 'group before leave';
CREATE temp TABLE grp_after AS
SELECT
  m.id
FROM
  public.messages m
WHERE
  m.thread_id =(
    SELECT
      id
    FROM
      grp)
  AND m.body = 'group after leave';
SELECT
  set_config('request.jwt.claims', '{"sub":"22222222-2222-2222-2222-222222222222"}', TRUE);
SELECT
  public.leave_group((
    SELECT
      id
    FROM grp));
SELECT
  throws_ok(format('select public.report_message(%L, %L, NULL)',(
        SELECT
          id
        FROM grp_after), 'spam'), 'P0001', 'message_unavailable', 'left member cannot report post-leave hidden message');
SELECT
  lives_ok(format('select public.report_message(%L, %L, NULL)',(
        SELECT
          id
        FROM grp_before), 'spam'), 'left member can report visible frozen message');
-- Cascades.
SELECT
  set_config('request.jwt.claims', '{"sub":"22222222-2222-2222-2222-222222222222"}', TRUE);
DELETE FROM public.posts
WHERE id =(
    SELECT
      id
    FROM
      nsfw_post);
SELECT
  ok((
      SELECT
        count(*) = 0
      FROM
        public.report_cycles rc
      WHERE
        rc.post_id =(
          SELECT
            id
          FROM
            nsfw_post))
        AND (
          SELECT
            count(*) = 0
          FROM
            public.reports r
          WHERE
            r.reporter_id = '22222222-2222-2222-2222-222222222222'
            AND r.reason_code = 'spam'
            AND r.cycle_id IN (
              SELECT
                id
              FROM
                public.report_cycles
              WHERE
                post_id =(
                  SELECT
                    id
                  FROM
                    nsfw_post))),
              'deleting target cascades cycles and reports');
DELETE FROM auth.users
WHERE id = '33333333-3333-3333-3333-333333333333';
SELECT
  is((
      SELECT
        count(*)::int
      FROM
        public.reports
      WHERE
        reporter_id = '33333333-3333-3333-3333-333333333333'), 0, 'deleting reporter cascades their reports');
SELECT
  *
FROM
  finish();
ROLLBACK;
