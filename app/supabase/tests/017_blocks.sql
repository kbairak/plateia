BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SET local search_path = extensions, public;
SELECT
  plan(67);
-- Extra user C for third-party group tests.
INSERT INTO auth.users(id, instance_id, aud, role, email, created_at, updated_at)
  VALUES ('33333333-3333-3333-3333-333333333333', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'block-c@example.com', now(), now());
INSERT INTO public.profiles(id, handle, languages)
  VALUES ('33333333-3333-3333-3333-333333333333', 'cora', ARRAY['en']);
-- Block RPC lifecycle ---------------------------------------------------------
SELECT
  set_config('request.jwt.claims', '', TRUE);
SELECT
  throws_ok($$ SELECT public.block_user('33333333-3333-3333-3333-333333333333'); $$, '28000', 'not_authenticated', 'unauthenticated block rejected');
SELECT
  set_config('request.jwt.claims', '{"sub":"22222222-2222-2222-2222-222222222222"}', TRUE);
SELECT
  throws_ok($$ SELECT public.block_user('22222222-2222-2222-2222-222222222222'); $$, '22023', 'invalid_target', 'self-block rejected');
SELECT
  is(has_table_privilege('authenticated', 'public.blocks', 'SELECT'),
    FALSE,
    'authenticated cannot read blocks table directly');
SELECT
  lives_ok($$ SELECT public.block_user('33333333-3333-3333-3333-333333333333'); $$, 'viewer can block cora');
SELECT
  lives_ok($$ SELECT public.block_user('33333333-3333-3333-3333-333333333333'); $$, 'repeat block is idempotent');
SELECT
  is((
      SELECT
        count(*)::int
      FROM
        public.blocks
      WHERE
        performer_id = '22222222-2222-2222-2222-222222222222'
        AND target_id = '33333333-3333-3333-3333-333333333333'
        AND ended_at IS NULL),
      1,
      'only one active block row per directed pair');
SELECT
  is((
      SELECT
        count(*)::int
      FROM
        public.get_my_blocks()
      WHERE
        target_id = '33333333-3333-3333-3333-333333333333'
        AND handle = 'cora'),
      1,
      'get_my_blocks returns own outgoing block with handle');
SELECT
  set_config('request.jwt.claims', '{"sub":"33333333-3333-3333-3333-333333333333"}', TRUE);
SELECT
  is((
      SELECT
        count(*)::int
      FROM
        public.get_my_blocks()),
      0,
      'reverse block status is not listed');
SELECT
  set_config('request.jwt.claims', '{"sub":"22222222-2222-2222-2222-222222222222"}', TRUE);
SELECT
  lives_ok($$ SELECT public.unblock_user('33333333-3333-3333-3333-333333333333'); $$, 'unblock succeeds');
SELECT
  ok((
      SELECT
        count(*) FILTER (WHERE ended_at IS NULL) = 0
        AND count(*) FILTER (WHERE ended_at IS NOT NULL) = 1
      FROM
        public.blocks
      WHERE
        performer_id = '22222222-2222-2222-2222-222222222222'
        AND target_id = '33333333-3333-3333-3333-333333333333'),
      'unblock ends active row and retains history');
SELECT
  lives_ok($$ SELECT public.block_user('33333333-3333-3333-3333-333333333333'); $$, 're-block succeeds');
SELECT
  ok((
      SELECT
        count(*) = 2
        AND count(*) FILTER (WHERE ended_at IS NULL) = 1
      FROM
        public.blocks
      WHERE
        performer_id = '22222222-2222-2222-2222-222222222222'
        AND target_id = '33333333-3333-3333-3333-333333333333'),
      're-block creates a new active row and keeps old row');
SELECT
  lives_ok($$ SELECT public.unblock_user('33333333-3333-3333-3333-333333333333'); $$, 'cleanup unblock succeeds');
SELECT
  set_config('request.jwt.claims', '{"sub":"33333333-3333-3333-3333-333333333333"}', TRUE);
SELECT
  lives_ok($$ SELECT public.block_user('22222222-2222-2222-2222-222222222222'); $$, 'reverse block succeeds');
SELECT
  set_config('request.jwt.claims', '{"sub":"22222222-2222-2222-2222-222222222222"}', TRUE);
SELECT
  lives_ok($$ SELECT public.block_user('33333333-3333-3333-3333-333333333333'); $$, 'mutual block succeeds');
SELECT
  is((
      SELECT
        count(*)::int
      FROM
        public.blocks
      WHERE
        ended_at IS NULL
        AND ((performer_id = '22222222-2222-2222-2222-222222222222'
            AND target_id = '33333333-3333-3333-3333-333333333333')
          OR (performer_id = '33333333-3333-3333-3333-333333333333'
            AND target_id = '22222222-2222-2222-2222-222222222222'))),
      2,
      'both directional block rows can be active');
SELECT
  lives_ok($$ SELECT public.unblock_user('33333333-3333-3333-3333-333333333333'); $$, 'viewer unblocks own row');
SELECT
  ok((
      SELECT
        NOT EXISTS (
          SELECT
            1
          FROM
            public.blocks
          WHERE
            performer_id = '22222222-2222-2222-2222-222222222222'
            AND target_id = '33333333-3333-3333-3333-333333333333'
            AND ended_at IS NULL)
          AND EXISTS (
            SELECT
              1
            FROM
              public.blocks
            WHERE
              performer_id = '33333333-3333-3333-3333-333333333333'
              AND target_id = '22222222-2222-2222-2222-222222222222'
              AND ended_at IS NULL)),
          'unblocking own row leaves reverse block active');
SELECT
  set_config('request.jwt.claims', '{"sub":"33333333-3333-3333-3333-333333333333"}', TRUE);
SELECT
  lives_ok($$ SELECT public.unblock_user('22222222-2222-2222-2222-222222222222'); $$, 'reverse cleanup unblock succeeds');
-- Discovery, shortlist, and swipes -------------------------------------------
SELECT
  set_config('request.jwt.claims', '{"sub":"22222222-2222-2222-2222-222222222222"}', TRUE);
CREATE temp TABLE target AS
SELECT
  p.id
FROM
  public.posts p
WHERE
  p.author_id = '11111111-1111-1111-1111-111111111111'
  AND p.status = 'open'
  AND p.expires_at > now()
ORDER BY
  p.created_at,
  p.id
LIMIT 1;
CREATE temp TABLE deck_target AS
SELECT
  p.id
FROM
  public.posts p
WHERE
  p.author_id = '11111111-1111-1111-1111-111111111111'
  AND p.id <>(
    SELECT
      id
    FROM
      target)
  AND p.is_remote = FALSE
  AND p.status = 'open'
  AND p.expires_at > now()
ORDER BY
  p.id
LIMIT 1;
CREATE temp TABLE viewer_post AS
SELECT
  public.create_post('viewer shortlist post', 3600, FALSE, 'en', TRUE, NULL, NULL, NULL) AS id;
CREATE temp TABLE viewer_post2 AS
SELECT
  public.create_post('viewer deck post', 3600, FALSE, 'en', TRUE, NULL, NULL, NULL) AS id;
SELECT
  public.swipe_post((
    SELECT
      id
    FROM target), 'interested');
SELECT
  set_config('request.jwt.claims', '{"sub":"11111111-1111-1111-1111-111111111111"}', TRUE);
SELECT
  public.swipe_post((
    SELECT
      id
    FROM viewer_post), 'interested');
SELECT
  set_config('request.jwt.claims', '{"sub":"22222222-2222-2222-2222-222222222222"}', TRUE);
SELECT
  ok((
      SELECT
        EXISTS (
          SELECT
            1
          FROM
            public.get_interested()
          WHERE
            post_id =(
              SELECT
                id
              FROM
                target))),
          'viewer shortlist sees author post before block');
SELECT
  set_config('request.jwt.claims', '{"sub":"11111111-1111-1111-1111-111111111111"}', TRUE);
SELECT
  ok((
      SELECT
        EXISTS (
          SELECT
            1
          FROM
            public.get_interested()
          WHERE
            post_id =(
              SELECT
                id
              FROM
                viewer_post))),
          'author shortlist sees viewer post before block');
SELECT
  set_config('request.jwt.claims', '{"sub":"22222222-2222-2222-2222-222222222222"}', TRUE);
SELECT
  ok((
      SELECT
        EXISTS (
          SELECT
            1
          FROM
            public.get_deck('near', 'recent', 100, TRUE, NULL)
          WHERE
            post_id =(
              SELECT
                id
              FROM
                deck_target))),
          'viewer deck sees author post before block');
SELECT
  set_config('request.jwt.claims', '{"sub":"11111111-1111-1111-1111-111111111111"}', TRUE);
SELECT
  ok((
      SELECT
        EXISTS (
          SELECT
            1
          FROM
            public.get_deck('remote', 'recent', 100, TRUE, NULL)
          WHERE
            post_id =(
              SELECT
                id
              FROM
                viewer_post2))),
          'author deck sees viewer post before block');
SELECT
  set_config('request.jwt.claims', '{"sub":"22222222-2222-2222-2222-222222222222"}', TRUE);
SELECT
  public.block_user('11111111-1111-1111-1111-111111111111');
SELECT
  ok((
      SELECT
        NOT EXISTS (
          SELECT
            1
          FROM
            public.get_deck('near', 'recent', 100, TRUE, NULL)
          WHERE
            post_id =(
              SELECT
                id
              FROM
                deck_target))),
          'viewer deck hides author post while blocked');
SELECT
  ok((
      SELECT
        NOT EXISTS (
          SELECT
            1
          FROM
            public.get_interested()
          WHERE
            post_id =(
              SELECT
                id
              FROM
                target))),
          'viewer shortlist hides author post while blocked');
SELECT
  is(public.count_my_interested(),
    0,
    'viewer shortlist count excludes blocked author post');
SELECT
  set_config('request.jwt.claims', '{"sub":"11111111-1111-1111-1111-111111111111"}', TRUE);
SELECT
  ok((
      SELECT
        NOT EXISTS (
          SELECT
            1
          FROM
            public.get_deck('remote', 'recent', 100, TRUE, NULL)
          WHERE
            post_id =(
              SELECT
                id
              FROM
                viewer_post2))),
          'author deck hides viewer post while blocked');
SELECT
  ok((
      SELECT
        NOT EXISTS (
          SELECT
            1
          FROM
            public.get_interested()
          WHERE
            post_id =(
              SELECT
                id
              FROM
                viewer_post))),
          'author shortlist hides viewer post while blocked');
SELECT
  is(public.count_my_interested(),
    0,
    'author shortlist count excludes blocked viewer post');
SELECT
  ok((
      SELECT
        (
          SELECT
            count(*)::int
          FROM
            public.swipes
          WHERE
            user_id = '22222222-2222-2222-2222-222222222222'
            AND post_id =(
              SELECT
                id
              FROM
                target)
              AND direction = 'interested') = 1
            AND (
              SELECT
                count(*)::int
              FROM
                public.swipes
              WHERE
                user_id = '11111111-1111-1111-1111-111111111111'
                AND post_id =(
                  SELECT
                    id
                  FROM
                    viewer_post)
                  AND direction = 'interested') = 1),
              'blocking retains swipe rows');
SELECT
  set_config('request.jwt.claims', '{"sub":"22222222-2222-2222-2222-222222222222"}', TRUE);
SELECT
  throws_ok(format('select public.swipe_post(%L, %L)',(
        SELECT
          id
        FROM deck_target), 'skipped'), 'P0001', 'post_unavailable', 'blocked post cannot be swiped directly');
SELECT
  throws_ok(format('select public.start_chat(%L)',(
        SELECT
          id
        FROM target)), 'P0001', 'post_unavailable', 'blocked post cannot start chat directly');
SELECT
  public.unblock_user('11111111-1111-1111-1111-111111111111');
SELECT
  ok((
      SELECT
        EXISTS (
          SELECT
            1
          FROM
            public.get_interested()
          WHERE
            post_id =(
              SELECT
                id
              FROM
                target))),
          'unblock restores viewer shortlist');
SELECT
  ok((
      SELECT
        EXISTS (
          SELECT
            1
          FROM
            public.get_deck('near', 'recent', 100, TRUE, NULL)
          WHERE
            post_id =(
              SELECT
                id
              FROM
                deck_target))),
          'unblock restores viewer deck');
SELECT
  set_config('request.jwt.claims', '{"sub":"11111111-1111-1111-1111-111111111111"}', TRUE);
SELECT
  ok((
      SELECT
        EXISTS (
          SELECT
            1
          FROM
            public.get_interested()
          WHERE
            post_id =(
              SELECT
                id
              FROM
                viewer_post))),
          'unblock restores author shortlist');
SELECT
  ok((
      SELECT
        EXISTS (
          SELECT
            1
          FROM
            public.get_deck('remote', 'recent', 100, TRUE, NULL)
          WHERE
            post_id =(
              SELECT
                id
              FROM
                viewer_post2))),
          'unblock restores author deck');
-- Direct thread display + RLS lockout ----------------------------------------
SELECT
  set_config('request.jwt.claims', '{"sub":"22222222-2222-2222-2222-222222222222"}', TRUE);
CREATE temp TABLE direct AS
SELECT
  public.start_chat((
    SELECT
      id
    FROM target)) AS id;
GRANT SELECT ON direct TO authenticated;
INSERT INTO public.messages(thread_id, sender_id, body, created_at)
  VALUES ((
      SELECT
        id
      FROM
        direct),
      '22222222-2222-2222-2222-222222222222',
      'before block',
      now() - INTERVAL '2 minutes');
INSERT INTO public.messages(thread_id, sender_id, body, created_at)
  VALUES ((
      SELECT
        id
      FROM
        direct),
      '11111111-1111-1111-1111-111111111111',
      'author reply',
      now() - INTERVAL '1 minute');
SELECT
  set_config('request.jwt.claims', '{"sub":"11111111-1111-1111-1111-111111111111"}', TRUE);
SELECT
  public.block_user('22222222-2222-2222-2222-222222222222');
SELECT
  ok((
      SELECT
        outgoing_block_active
        AND composer_blocked
        AND incoming_blocker_handle IS NULL
      FROM
        public.get_thread((
          SELECT
            id
          FROM direct))),
      'direct blocker sees outgoing block state');
SELECT
  set_config('request.jwt.claims', '{"sub":"22222222-2222-2222-2222-222222222222"}', TRUE);
SELECT
  ok((
      SELECT
        NOT outgoing_block_active
        AND composer_blocked
        AND incoming_blocker_handle = 'martha'
        AND post_unavailable
        AND post_excerpt IS NULL
      FROM
        public.get_thread((
          SELECT
            id
          FROM direct))),
      'direct target sees incoming placeholder and hidden post');
SELECT
  set_config('request.jwt.claims', '{"sub":"11111111-1111-1111-1111-111111111111"}', TRUE);
SELECT
  ok((
      SELECT
        other_blocked
        AND NOT post_unavailable
      FROM
        public.get_my_threads(30, NULL, NULL, NULL, NULL)
      WHERE
        thread_id =(
          SELECT
            id
          FROM
            direct)),
        'direct thread list marks blocked target for blocker');
SELECT
  set_config('request.jwt.claims', '{"sub":"22222222-2222-2222-2222-222222222222"}', TRUE);
SELECT
  ok((
      SELECT
        NOT other_blocked
        AND post_unavailable
        AND post_excerpt IS NULL
        AND last_body = 'author reply'
      FROM
        public.get_my_threads(30, NULL, NULL, NULL, NULL)
      WHERE
        thread_id =(
          SELECT
            id
          FROM
            direct)),
        'direct thread list keeps history and hides blocked post');
SET LOCAL ROLE authenticated;
SELECT
  throws_ok(format('insert into public.messages(thread_id, sender_id, body) values (%L, %L, %L)',(
        SELECT
          id
        FROM direct), '22222222-2222-2222-2222-222222222222', 'blocked send'), '42501', NULL, 'target cannot insert direct message');
SELECT
  throws_ok(format('insert into public.messages(thread_id, sender_id, body) values (%L, %L, %L)',(
        SELECT
          id
        FROM direct), '11111111-1111-1111-1111-111111111111', 'blocked send'), '42501', NULL, 'blocker cannot insert direct message');
RESET ROLE;
SET LOCAL ROLE authenticated;
SELECT
  count(*) AS visible_direct
FROM
  public.messages
WHERE
  thread_id =(
    SELECT
      id
    FROM
      direct);
\gset
RESET ROLE;
SELECT
  is(:visible_direct::int,
    2,
    'direct old history remains visible under RLS');
SELECT
  set_config('request.jwt.claims', '{"sub":"11111111-1111-1111-1111-111111111111"}', TRUE);
SELECT
  ok(NOT (
      SELECT
        can_add_to_group
      FROM
        public.get_thread((
          SELECT
            id
          FROM direct))),
      'add-to-group hidden when direct pair is blocked');
SELECT
  set_config('request.jwt.claims', '{"sub":"22222222-2222-2222-2222-222222222222"}', TRUE);
SELECT
  public.block_user('11111111-1111-1111-1111-111111111111');
SELECT
  ok((
      SELECT
        outgoing_block_active
        AND composer_blocked
        AND incoming_blocker_handle = 'martha'
      FROM
        public.get_thread((
          SELECT
            id
          FROM direct))),
      'both directions active: viewer sees own block and author incoming handle');
SELECT
  set_config('request.jwt.claims', '{"sub":"11111111-1111-1111-1111-111111111111"}', TRUE);
SELECT
  ok((
      SELECT
        outgoing_block_active
        AND composer_blocked
        AND incoming_blocker_handle = 'you'
      FROM
        public.get_thread((
          SELECT
            id
          FROM direct))),
      'both directions active: author sees own block and viewer incoming handle');
SELECT
  public.unblock_user('22222222-2222-2222-2222-222222222222');
SELECT
  set_config('request.jwt.claims', '{"sub":"22222222-2222-2222-2222-222222222222"}', TRUE);
SELECT
  public.unblock_user('11111111-1111-1111-1111-111111111111');
-- Group originator block -----------------------------------------------------
SELECT
  set_config('request.jwt.claims', '{"sub":"33333333-3333-3333-3333-333333333333"}', TRUE);
SELECT
  public.swipe_post((
    SELECT
      id
    FROM target), 'interested');
CREATE temp TABLE cora_direct AS
SELECT
  public.start_chat((
    SELECT
      id
    FROM target)) AS id;
INSERT INTO public.messages(thread_id, sender_id, body)
  VALUES ((
      SELECT
        id
      FROM
        cora_direct),
      '33333333-3333-3333-3333-333333333333',
      'cora direct');
SELECT
  set_config('request.jwt.claims', '{"sub":"11111111-1111-1111-1111-111111111111"}', TRUE);
CREATE temp TABLE grp AS
SELECT
  public.sync_post_group_members((
    SELECT
      id
    FROM target), ARRAY['22222222-2222-2222-2222-222222222222', '33333333-3333-3333-3333-333333333333']::uuid[]) AS id;
GRANT SELECT ON grp TO authenticated;
INSERT INTO public.messages(thread_id, sender_id, body, created_at)
  VALUES ((
      SELECT
        id
      FROM
        grp),
      '22222222-2222-2222-2222-222222222222',
      'viewer before block',
      now() - INTERVAL '2 minutes');
INSERT INTO public.messages(thread_id, sender_id, body, created_at)
  VALUES ((
      SELECT
        id
      FROM
        grp),
      '33333333-3333-3333-3333-333333333333',
      'cora before block',
      now() - INTERVAL '1 minute');
INSERT INTO public.push_subscriptions(user_id, endpoint, p256dh, auth)
VALUES
  ('11111111-1111-1111-1111-111111111111', 'https://push.test/block-author', 'p256dh-a', 'auth-a'),
('22222222-2222-2222-2222-222222222222', 'https://push.test/block-viewer', 'p256dh-v', 'auth-v');
SELECT
  public.block_user('22222222-2222-2222-2222-222222222222');
UPDATE
  public.blocks
SET
  started_at = now() - INTERVAL '1 minute'
WHERE
  performer_id = '11111111-1111-1111-1111-111111111111'
  AND target_id = '22222222-2222-2222-2222-222222222222'
  AND ended_at IS NULL;
UPDATE
  public.thread_participants
SET
  last_read_at = now() - INTERVAL '30 seconds'
WHERE
  thread_id =(
    SELECT
      id
    FROM
      grp)
  AND user_id = '22222222-2222-2222-2222-222222222222';
UPDATE
  public.thread_participants
SET
  last_read_at = now()
WHERE
  thread_id =(
    SELECT
      id
    FROM
      direct)
  AND user_id = '22222222-2222-2222-2222-222222222222';
CREATE temp TABLE q_mark AS
SELECT
  COALESCE(max(id), 0) AS id
FROM
  net.http_request_queue;
SET LOCAL ROLE authenticated;
SELECT
  set_config('request.jwt.claims', '{"sub":"33333333-3333-3333-3333-333333333333"}', TRUE);
INSERT INTO public.messages(thread_id, sender_id, body)
  VALUES ((
      SELECT
        id
      FROM
        grp),
      '33333333-3333-3333-3333-333333333333',
      'cora after block');
RESET ROLE;
SELECT
  set_config('request.jwt.claims', '{"sub":"11111111-1111-1111-1111-111111111111"}', TRUE);
SELECT
  ok((
      SELECT
        bool_and(
          CASE WHEN m ->> 'user_id' = '22222222-2222-2222-2222-222222222222' THEN
            (m ->> 'blocked')::boolean = TRUE
          ELSE
            (m ->> 'blocked')::boolean = FALSE
          END)
      FROM
        jsonb_array_elements((
          SELECT
            members
          FROM public.get_thread((
            SELECT
              id
            FROM grp)))) m)
      AND (
        SELECT
          NOT composer_blocked
          AND incoming_blocker_handle IS NULL
          AND NOT post_unavailable
        FROM
          public.get_thread((
            SELECT
              id
            FROM grp))),
        'group owner sees blocked member label and can still send');
SELECT
  set_config('request.jwt.claims', '{"sub":"33333333-3333-3333-3333-333333333333"}', TRUE);
SELECT
  ok((
      SELECT
        bool_and(
          CASE WHEN m ->> 'user_id' = '22222222-2222-2222-2222-222222222222' THEN
            (m ->> 'blocked')::boolean = TRUE
          ELSE
            (m ->> 'blocked')::boolean = FALSE
          END)
      FROM
        jsonb_array_elements((
          SELECT
            members
          FROM public.get_thread((
            SELECT
              id
            FROM grp)))) m)
      AND (
        SELECT
          NOT composer_blocked
          AND NOT post_unavailable
        FROM
          public.get_thread((
            SELECT
              id
            FROM grp))),
        'third party sees blocked member label and remains unrestricted');
SELECT
  set_config('request.jwt.claims', '{"sub":"22222222-2222-2222-2222-222222222222"}', TRUE);
SELECT
  ok((
      SELECT
        composer_blocked
        AND incoming_blocker_handle = 'martha'
        AND NOT outgoing_block_active
        AND post_unavailable
        AND post_excerpt IS NULL
      FROM
        public.get_thread((
          SELECT
            id
          FROM grp))),
      'group target sees frozen state, placeholder, and hidden post');
SET LOCAL ROLE authenticated;
SELECT
  count(*) AS viewer_group_visible
FROM
  public.messages
WHERE
  thread_id =(
    SELECT
      id
    FROM
      grp);
\gset
RESET ROLE;
SELECT
  is(:viewer_group_visible::int,
    2,
    'target RLS sees only messages up to block start');
SELECT
  set_config('request.jwt.claims', '{"sub":"33333333-3333-3333-3333-333333333333"}', TRUE);
SET LOCAL ROLE authenticated;
SELECT
  count(*) AS cora_group_visible
FROM
  public.messages
WHERE
  thread_id =(
    SELECT
      id
    FROM
      grp);
\gset
RESET ROLE;
SELECT
  is(:cora_group_visible::int,
    3,
    'third party RLS still sees post-block message');
SET LOCAL ROLE authenticated;
SELECT
  throws_ok(format('insert into public.messages(thread_id, sender_id, body) values (%L, %L, %L)',(
        SELECT
          id
        FROM grp), '22222222-2222-2222-2222-222222222222', 'blocked group send'), '42501', 'new row violates row-level security policy for table "messages"', 'muted group target cannot insert message');
RESET ROLE;
SELECT
  set_config('request.jwt.claims', '{"sub":"22222222-2222-2222-2222-222222222222"}', TRUE);
SELECT
  ok((
      SELECT
        last_body = 'cora before block'
        AND post_unavailable
        AND NOT unread
      FROM
        public.get_my_threads(30, NULL, NULL, NULL, NULL)
      WHERE
        thread_id =(
          SELECT
            id
          FROM
            grp)),
        'target chat list keeps visible preview, hides post, no hidden unread');
SELECT
  is(public._unread_thread_count_for('22222222-2222-2222-2222-222222222222'),
    0,
    'target unread badge excludes hidden post-block messages');
SELECT
  is((
      SELECT
        count(*)::int
      FROM
        net.http_request_queue
      WHERE
        id >(
          SELECT
            id
          FROM
            q_mark)),
        1,
        'push trigger skips blocked group target');
SELECT
  ok((
      SELECT
        bool_and(e ->> 'endpoint' = 'https://push.test/block-author')
      FROM
        net.http_request_queue q,
        jsonb_array_elements((convert_from(q.body, 'UTF8')::jsonb) -> 'subscriptions') e
      WHERE
        q.id >(
          SELECT
            id
          FROM
            q_mark)),
        'push queue contains only non-blocked recipient device');
-- Non-originator block does not restrict group --------------------------------
SELECT
  set_config('request.jwt.claims', '{"sub":"33333333-3333-3333-3333-333333333333"}', TRUE);
SELECT
  public.block_user('11111111-1111-1111-1111-111111111111');
SET LOCAL ROLE authenticated;
SELECT
  lives_ok(format('insert into public.messages(thread_id, sender_id, body) values (%L, %L, %L)',(
        SELECT
          id
        FROM grp), '33333333-3333-3333-3333-333333333333', 'cora non-originator still sends'), 'non-originator block does not mute sender');
RESET ROLE;
SELECT
  set_config('request.jwt.claims', '{"sub":"11111111-1111-1111-1111-111111111111"}', TRUE);
SET LOCAL ROLE authenticated;
SELECT
  lives_ok(format('insert into public.messages(thread_id, sender_id, body) values (%L, %L, %L)',(
        SELECT
          id
        FROM grp), '11111111-1111-1111-1111-111111111111', 'owner still sends'), 'owner remains active in non-originator-blocked group');
RESET ROLE;
-- Group candidate + sync guards ----------------------------------------------
SELECT
  ok((
      SELECT
        in_group
        AND blocked_by_me
      FROM
        public.get_post_group_candidates((
          SELECT
            id
          FROM target))
      WHERE
        user_id = '22222222-2222-2222-2222-222222222222'), 'candidate list retains existing blocked member');
SELECT
  ok((
      SELECT
        in_group
        AND NOT blocked_by_me
      FROM
        public.get_post_group_candidates((
          SELECT
            id
          FROM target))
      WHERE
        user_id = '33333333-3333-3333-3333-333333333333'), 'candidate list keeps existing unblocked third party');
SELECT
  lives_ok(format('select public.sync_post_group_members(%L, ARRAY[%L, %L]::uuid[])',(
        SELECT
          id
        FROM target), '22222222-2222-2222-2222-222222222222', '33333333-3333-3333-3333-333333333333'), 'sync allows existing blocked member in target list');
SELECT
  lives_ok(format('select public.sync_post_group_members(%L, ARRAY[%L]::uuid[])',(
        SELECT
          id
        FROM target), '33333333-3333-3333-3333-333333333333'), 'explicit sync can remove member');
SELECT
  ok((
      SELECT
        NOT EXISTS (
          SELECT
            1
          FROM
            public.get_post_group_candidates((
              SELECT
                id
              FROM target))
          WHERE
            user_id = '22222222-2222-2222-2222-222222222222')),
        'candidate list omits blocked non-member');
SELECT
  throws_ok(format('select public.sync_post_group_members(%L, ARRAY[%L, %L]::uuid[])',(
        SELECT
          id
        FROM target), '22222222-2222-2222-2222-222222222222', '33333333-3333-3333-3333-333333333333'), '22023', 'invalid_group_member', 'sync rejects re-adding blocked member');
SELECT
  throws_ok(format('select public.add_peer_to_post_group(%L)',(
        SELECT
          id
        FROM direct)), '22023', 'invalid_group_member', 'add_peer rejects blocked pair');
-- Account deletion cascade ---------------------------------------------------
SELECT
  set_config('request.jwt.claims', '{"sub":"33333333-3333-3333-3333-333333333333"}', TRUE);
SELECT
  lives_ok($$ SELECT public.delete_my_account(); $$, 'deleting account succeeds');
SELECT
  is((
      SELECT
        count(*)::int
      FROM
        public.blocks
      WHERE
        performer_id = '33333333-3333-3333-3333-333333333333'
        OR target_id = '33333333-3333-3333-3333-333333333333'),
      0,
      'account deletion cascades block rows');
SELECT
  *
FROM
  finish();
ROLLBACK;
