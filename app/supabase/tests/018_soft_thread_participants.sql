BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SET local search_path = extensions, public;
SELECT
  plan(19);
INSERT INTO auth.users(id, instance_id, aud, role, email, created_at, updated_at)
VALUES
  ('33333333-3333-3333-3333-333333333333', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'soft-b@example.com', now(), now()),
('44444444-4444-4444-4444-444444444444', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'soft-c@example.com', now(), now());
INSERT INTO public.profiles(id, handle, languages)
VALUES
  ('33333333-3333-3333-3333-333333333333', 'babs', ARRAY['en']),
('44444444-4444-4444-4444-444444444444', 'cora', ARRAY['en']);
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
-- B and C start direct chats with the author.
SELECT
  set_config('request.jwt.claims', '{"sub":"33333333-3333-3333-3333-333333333333"}', TRUE);
SELECT
  public.swipe_post((
    SELECT
      id
    FROM target), 'interested');
CREATE temp TABLE b_direct AS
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
        b_direct),
      '33333333-3333-3333-3333-333333333333',
      'B says hi');
SELECT
  set_config('request.jwt.claims', '{"sub":"44444444-4444-4444-4444-444444444444"}', TRUE);
SELECT
  public.swipe_post((
    SELECT
      id
    FROM target), 'interested');
CREATE temp TABLE c_direct AS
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
        c_direct),
      '44444444-4444-4444-4444-444444444444',
      'C says hi');
-- Author creates the group with both.
SELECT
  set_config('request.jwt.claims', '{"sub":"11111111-1111-1111-1111-111111111111"}', TRUE);
CREATE temp TABLE grp AS
SELECT
  public.sync_post_group_members((
    SELECT
      id
    FROM target), ARRAY['33333333-3333-3333-3333-333333333333', '44444444-4444-4444-4444-444444444444']::uuid[]) AS id;
GRANT SELECT ON grp TO authenticated;
INSERT INTO public.messages(thread_id, sender_id, body)
  VALUES ((
      SELECT
        id
      FROM
        grp),
      '11111111-1111-1111-1111-111111111111',
      'group hello');
SELECT
  is((
      SELECT
        count(*)::int
      FROM
        public.thread_participants
      WHERE
        thread_id =(
          SELECT
            id
          FROM
            grp)
          AND left_at IS NULL),
        3,
        'initial group has three active participants');
-- B leaves: row is voluntary-left, readable frozen, inactive for sends.
SELECT
  set_config('request.jwt.claims', '{"sub":"33333333-3333-3333-3333-333333333333"}', TRUE);
SELECT
  lives_ok(format('select public.leave_group(%L)',(
        SELECT
          id
        FROM grp)), 'member leave succeeds');
SELECT
  ok((
      SELECT
        count(*) = 1
        AND bool_and(left_at IS NOT NULL
          AND left_reason = 'left')
      FROM
        public.thread_participants
      WHERE
        thread_id =(
          SELECT
            id
          FROM
            grp)
          AND user_id = '33333333-3333-3333-3333-333333333333'),
        'leaving sets left_at and left_reason left');
SELECT
  is(public._is_thread_member((
      SELECT
        id
      FROM grp)),
    FALSE,
    'voluntary-left participant is not an active member');
SELECT
  ok((
      SELECT
        kind = 'group'
        AND my_status = 'left'
      FROM
        public.get_thread((
          SELECT
            id
          FROM grp))),
      'left participant reads frozen thread detail');
SELECT
  ok((
      SELECT
        my_status = 'left'
        AND NOT unread
      FROM
        public.get_my_threads(30, NULL, NULL, NULL, NULL)
      WHERE
        thread_id =(
          SELECT
            id
          FROM
            grp)),
        'left group stays in chat list frozen and unread false');
SET LOCAL ROLE authenticated;
SELECT
  throws_ok(format('insert into public.messages(thread_id, sender_id, body) values (%L, %L, %L)',(
        SELECT
          id
        FROM grp), '33333333-3333-3333-3333-333333333333', 'after leaving'), '42501', 'new row violates row-level security policy for table "messages"', 'left participant cannot insert messages');
RESET ROLE;
SELECT
  lives_ok(format('select public.leave_group(%L)',(
        SELECT
          id
        FROM grp)), 'leaving twice is an idempotent no-op');
-- Remaining owner sees active members only and cannot add B back.
SELECT
  set_config('request.jwt.claims', '{"sub":"11111111-1111-1111-1111-111111111111"}', TRUE);
SELECT
  ok((
      SELECT
        member_count = 2
        AND jsonb_array_length(members) = 2
      FROM
        public.get_thread((
          SELECT
            id
          FROM grp))),
      'member count and member list exclude left participant');
SELECT
  is((
      SELECT
        count(*)::int
      FROM
        public.get_post_group_candidates((
          SELECT
            id
          FROM target))
      WHERE
        user_id = '33333333-3333-3333-3333-333333333333'), 0, 'candidate list omits voluntary-left participant');
SELECT
  throws_ok(format('select public.sync_post_group_members(%L, ARRAY[%L, %L]::uuid[])',(
        SELECT
          id
        FROM target), '33333333-3333-3333-3333-333333333333', '44444444-4444-4444-4444-444444444444'), '22023', 'member_left', 'owner cannot re-add voluntary leaver');
-- Self rejoin restores active membership.
SELECT
  set_config('request.jwt.claims', '{"sub":"33333333-3333-3333-3333-333333333333"}', TRUE);
SELECT
  lives_ok(format('select public.rejoin_group(%L)',(
        SELECT
          id
        FROM grp)), 'voluntary leaver can self-rejoin');
SELECT
  ok((
      SELECT
        count(*) = 1
        AND bool_and(left_at IS NULL
          AND left_reason IS NULL)
      FROM
        public.thread_participants
      WHERE
        thread_id =(
          SELECT
            id
          FROM
            grp)
          AND user_id = '33333333-3333-3333-3333-333333333333'),
        'rejoin clears left state on same row');
SELECT
  ok((
      SELECT
        kind = 'group'
        AND my_status = 'active'
      FROM
        public.get_thread((
          SELECT
            id
          FROM grp))),
      'rejoined member is active again');
-- Owner removal is a distinct state, re-addable.
SELECT
  set_config('request.jwt.claims', '{"sub":"11111111-1111-1111-1111-111111111111"}', TRUE);
SELECT
  lives_ok(format('select public.sync_post_group_members(%L, ARRAY[%L]::uuid[])',(
        SELECT
          id
        FROM target), '33333333-3333-3333-3333-333333333333'), 'owner removes member');
SELECT
  ok((
      SELECT
        count(*) = 1
        AND bool_and(left_at IS NOT NULL
          AND left_reason = 'removed')
      FROM
        public.thread_participants
      WHERE
        thread_id =(
          SELECT
            id
          FROM
            grp)
          AND user_id = '44444444-4444-4444-4444-444444444444'),
        'owner removal sets left_reason removed');
SELECT
  set_config('request.jwt.claims', '{"sub":"44444444-4444-4444-4444-444444444444"}', TRUE);
SELECT
  throws_ok(format('select public.rejoin_group(%L)',(
        SELECT
          id
        FROM grp)), '42501', 'forbidden', 'removed member cannot self-rejoin');
SELECT
  set_config('request.jwt.claims', '{"sub":"11111111-1111-1111-1111-111111111111"}', TRUE);
SELECT
  lives_ok(format('select public.sync_post_group_members(%L, ARRAY[%L, %L]::uuid[])',(
        SELECT
          id
        FROM target), '33333333-3333-3333-3333-333333333333', '44444444-4444-4444-4444-444444444444'), 'owner can re-add removed member');
SELECT
  ok((
      SELECT
        count(*) = 1
        AND bool_and(left_at IS NULL
          AND left_reason IS NULL)
      FROM
        public.thread_participants
      WHERE
        thread_id =(
          SELECT
            id
          FROM
            grp)
          AND user_id = '44444444-4444-4444-4444-444444444444'),
        're-added removed member revives active row');
SELECT
  *
FROM
  finish();
ROLLBACK;
