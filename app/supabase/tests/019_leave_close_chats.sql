BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SET local search_path = extensions, public;
SELECT
  plan(38);
CREATE temp TABLE target AS
SELECT
  p.id
FROM
  public.posts p
WHERE
  p.author_id = '11111111-1111-1111-1111-111111111111'
  AND p.status = 'open'
  AND p.expires_at > now()
LIMIT 1;
-- Viewer starts direct chat and author creates group with viewer.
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
      'direct hello');
SELECT
  set_config('request.jwt.claims', '{"sub":"11111111-1111-1111-1111-111111111111"}', TRUE);
CREATE temp TABLE grp AS
SELECT
  public.sync_post_group_members((
    SELECT
      id
    FROM target), ARRAY['22222222-2222-2222-2222-222222222222']::uuid[]) AS id;
GRANT SELECT ON grp TO authenticated;
INSERT INTO public.messages(thread_id, sender_id, body)
  VALUES ((
      SELECT
        id
      FROM
        grp),
      '11111111-1111-1111-1111-111111111111',
      'group hello');
-- Group close/reopen lifecycle.
SELECT
  lives_ok(format('select public.close_thread(%L)',(
        SELECT
          id
        FROM grp)), 'owner closes group');
SELECT
  ok((
      SELECT
        closed_at IS NOT NULL
      FROM
        public.threads
      WHERE
        id =(
          SELECT
            id
          FROM
            grp)),
        'group close sets threads.closed_at');
SELECT
  set_config('request.jwt.claims', '{"sub":"22222222-2222-2222-2222-222222222222"}', TRUE);
SELECT
  throws_ok(format('select public.close_thread(%L)',(
        SELECT
          id
        FROM grp)), '42501', 'forbidden', 'non-owner cannot close group');
SELECT
  throws_ok(format('select public.reopen_thread(%L)',(
        SELECT
          id
        FROM grp)), '42501', 'forbidden', 'non-owner cannot reopen group');
SELECT
  ok((
      SELECT
        chat_closed
      FROM
        public.get_thread((
          SELECT
            id
          FROM grp))),
      'closed group reports chat_closed');
SET LOCAL ROLE authenticated;
SELECT
  throws_ok(format('insert into public.messages(thread_id, sender_id, body) values (%L, %L, %L)',(
        SELECT
          id
        FROM grp), '22222222-2222-2222-2222-222222222222', 'closed group send'), '42501', 'new row violates row-level security policy for table "messages"', 'member cannot send in closed group');
RESET ROLE;
SELECT
  set_config('request.jwt.claims', '{"sub":"11111111-1111-1111-1111-111111111111"}', TRUE);
SET LOCAL ROLE authenticated;
SELECT
  throws_ok(format('insert into public.messages(thread_id, sender_id, body) values (%L, %L, %L)',(
        SELECT
          id
        FROM grp), '11111111-1111-1111-1111-111111111111', 'closed group owner send'), '42501', 'new row violates row-level security policy for table "messages"', 'owner cannot send in closed group');
RESET ROLE;
SELECT
  set_config('request.jwt.claims', '{"sub":"22222222-2222-2222-2222-222222222222"}', TRUE);
SELECT
  lives_ok(format('select public.leave_group(%L)',(
        SELECT
          id
        FROM grp)), 'member can leave while group closed');
SELECT
  lives_ok(format('select public.rejoin_group(%L)',(
        SELECT
          id
        FROM grp)), 'member can rejoin while group closed');
SELECT
  ok((
      SELECT
        chat_closed
        AND my_status = 'active'
      FROM
        public.get_thread((
          SELECT
            id
          FROM grp))),
      'rejoined member still sees closed state');
SELECT
  set_config('request.jwt.claims', '{"sub":"11111111-1111-1111-1111-111111111111"}', TRUE);
SELECT
  lives_ok(format('select public.reopen_thread(%L)',(
        SELECT
          id
        FROM grp)), 'owner reopens group');
SELECT
  ok((
      SELECT
        closed_at IS NULL
      FROM
        public.threads
      WHERE
        id =(
          SELECT
            id
          FROM
            grp)),
        'reopen clears threads.closed_at');
SELECT
  lives_ok(format('select public.close_thread(%L)',(
        SELECT
          id
        FROM grp)), 'owner closes group again');
SELECT
  lives_ok(format('select public.close_thread(%L)',(
        SELECT
          id
        FROM grp)), 'closing closed group is idempotent');
SELECT
  lives_ok(format('select public.reopen_thread(%L)',(
        SELECT
          id
        FROM grp)), 'reopening open group is idempotent');
SET LOCAL ROLE authenticated;
SELECT
  lives_ok(format('insert into public.messages(thread_id, sender_id, body) values (%L, %L, %L)',(
        SELECT
          id
        FROM grp), '11111111-1111-1111-1111-111111111111', 'open again'), 'owner can send after reopen');
RESET ROLE;
-- Rejoin blocked in either direction.
SELECT
  set_config('request.jwt.claims', '{"sub":"22222222-2222-2222-2222-222222222222"}', TRUE);
SELECT
  lives_ok(format('select public.leave_group(%L)',(
        SELECT
          id
        FROM grp)), 'member leaves before block test');
SELECT
  set_config('request.jwt.claims', '{"sub":"11111111-1111-1111-1111-111111111111"}', TRUE);
SELECT
  lives_ok(format('select public.block_user(%L)', '22222222-2222-2222-2222-222222222222'), 'owner blocks leaver');
SELECT
  set_config('request.jwt.claims', '{"sub":"22222222-2222-2222-2222-222222222222"}', TRUE);
SELECT
  throws_ok(format('select public.rejoin_group(%L)',(
        SELECT
          id
        FROM grp)), 'P0001', 'rejoin_blocked', 'blocked leaver cannot rejoin');
SELECT
  set_config('request.jwt.claims', '{"sub":"11111111-1111-1111-1111-111111111111"}', TRUE);
SELECT
  lives_ok(format('select public.unblock_user(%L)', '22222222-2222-2222-2222-222222222222'), 'owner unblocks leaver');
SELECT
  set_config('request.jwt.claims', '{"sub":"22222222-2222-2222-2222-222222222222"}', TRUE);
SELECT
  lives_ok(format('select public.rejoin_group(%L)',(
        SELECT
          id
        FROM grp)), 'unblocked leaver can rejoin');
-- Direct per-member close flags.
SELECT
  lives_ok(format('select public.close_thread(%L)',(
        SELECT
          id
        FROM direct)), 'viewer closes direct chat');
SELECT
  ok((
      SELECT
        count(*) FILTER (WHERE user_id = '22222222-2222-2222-2222-222222222222'
          AND closed_at IS NOT NULL) = 1
        AND count(*) FILTER (WHERE user_id = '11111111-1111-1111-1111-111111111111'
          AND closed_at IS NOT NULL) = 0
      FROM
        public.thread_participants
      WHERE
        thread_id =(
          SELECT
            id
          FROM
            direct)),
        'direct close sets only caller close flag');
SELECT
  ok((
      SELECT
        you_closed
        AND NOT other_closed
        AND chat_closed
      FROM
        public.get_thread((
          SELECT
            id
          FROM direct))),
      'viewer sees own direct close state');
SET LOCAL ROLE authenticated;
SELECT
  throws_ok(format('insert into public.messages(thread_id, sender_id, body) values (%L, %L, %L)',(
        SELECT
          id
        FROM direct), '22222222-2222-2222-2222-222222222222', 'closed direct viewer'), '42501', 'new row violates row-level security policy for table "messages"', 'viewer cannot send in direct closed chat');
SELECT
  throws_ok(format('insert into public.messages(thread_id, sender_id, body) values (%L, %L, %L)',(
        SELECT
          id
        FROM direct), '11111111-1111-1111-1111-111111111111', 'closed direct author'), '42501', 'new row violates row-level security policy for table "messages"', 'author cannot send when viewer closed direct chat');
RESET ROLE;
SELECT
  set_config('request.jwt.claims', '{"sub":"11111111-1111-1111-1111-111111111111"}', TRUE);
SELECT
  ok((
      SELECT
        NOT you_closed
        AND other_closed
        AND chat_closed
      FROM
        public.get_thread((
          SELECT
            id
          FROM direct))),
      'author sees other direct close state');
SELECT
  lives_ok(format('select public.close_thread(%L)',(
        SELECT
          id
        FROM direct)), 'author also closes direct chat');
SELECT
  ok((
      SELECT
        count(*) FILTER (WHERE closed_at IS NOT NULL) = 2
      FROM
        public.thread_participants
      WHERE
        thread_id =(
          SELECT
            id
          FROM
            direct)),
        'both direct close flags active');
SELECT
  set_config('request.jwt.claims', '{"sub":"22222222-2222-2222-2222-222222222222"}', TRUE);
SELECT
  lives_ok(format('select public.reopen_thread(%L)',(
        SELECT
          id
        FROM direct)), 'viewer reopens own direct flag');
SELECT
  ok((
      SELECT
        count(*) FILTER (WHERE closed_at IS NOT NULL) = 1
        AND bool_and(
          CASE WHEN user_id = '11111111-1111-1111-1111-111111111111' THEN
            closed_at IS NOT NULL
          ELSE
            TRUE
          END)
      FROM
        public.thread_participants
      WHERE
        thread_id =(
          SELECT
            id
          FROM
            direct))
        AND (
          SELECT
            chat_closed
          FROM
            public.get_thread((
              SELECT
                id
              FROM direct))),
          'viewer reopen leaves author flag and chat still closed');
SET LOCAL ROLE authenticated;
SELECT
  throws_ok(format('insert into public.messages(thread_id, sender_id, body) values (%L, %L, %L)',(
        SELECT
          id
        FROM direct), '22222222-2222-2222-2222-222222222222', 'still closed'), '42501', 'new row violates row-level security policy for table "messages"', 'viewer still cannot send until author reopens');
RESET ROLE;
SELECT
  set_config('request.jwt.claims', '{"sub":"11111111-1111-1111-1111-111111111111"}', TRUE);
SELECT
  lives_ok(format('select public.reopen_thread(%L)',(
        SELECT
          id
        FROM direct)), 'author reopens own direct flag');
SELECT
  ok((
      SELECT
        count(*) FILTER (WHERE closed_at IS NOT NULL) = 0
      FROM
        public.thread_participants
      WHERE
        thread_id =(
          SELECT
            id
          FROM
            direct))
        AND (
          SELECT
            NOT chat_closed
          FROM
            public.get_thread((
              SELECT
                id
              FROM direct))),
          'reopening both restores direct chat');
SELECT
  set_config('request.jwt.claims', '{"sub":"22222222-2222-2222-2222-222222222222"}', TRUE);
SET LOCAL ROLE authenticated;
SELECT
  lives_ok(format('insert into public.messages(thread_id, sender_id, body) values (%L, %L, %L)',(
        SELECT
          id
        FROM direct), '22222222-2222-2222-2222-222222222222', 'open again'), 'viewer can send after both reopen');
RESET ROLE;
SELECT
  lives_ok(format('select public.reopen_thread(%L)',(
        SELECT
          id
        FROM direct)), 'reopening already open direct chat is idempotent');
-- Reopen never bypasses a block.
SELECT
  set_config('request.jwt.claims', '{"sub":"11111111-1111-1111-1111-111111111111"}', TRUE);
SELECT
  lives_ok(format('select public.block_user(%L)', '22222222-2222-2222-2222-222222222222'), 'author blocks after reopen');
SELECT
  set_config('request.jwt.claims', '{"sub":"22222222-2222-2222-2222-222222222222"}', TRUE);
SET LOCAL ROLE authenticated;
SELECT
  throws_ok(format('insert into public.messages(thread_id, sender_id, body) values (%L, %L, %L)',(
        SELECT
          id
        FROM direct), '22222222-2222-2222-2222-222222222222', 'blocked after reopen'), '42501', 'new row violates row-level security policy for table "messages"', 'reopen does not bypass active block');
RESET ROLE;
SELECT
  *
FROM
  finish();
ROLLBACK;
