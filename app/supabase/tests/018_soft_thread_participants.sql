BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SET local search_path = extensions, public;
SELECT
  plan(12);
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
-- B leaves: row is soft-deleted, access and sends are inactive.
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
        AND bool_and(left_at IS NOT NULL)
      FROM
        public.thread_participants
      WHERE
        thread_id =(
          SELECT
            id
          FROM
            grp)
          AND user_id = '33333333-3333-3333-3333-333333333333'),
        'leaving sets left_at and keeps participant row');
SELECT
  is(public._is_thread_member((
      SELECT
        id
      FROM grp)),
    FALSE,
    'soft-deleted participant is not an active member');
SELECT
  is((
      SELECT
        count(*)::int
      FROM
        public.get_my_threads(30, NULL, NULL, NULL, NULL)
      WHERE
        thread_id =(
          SELECT
            id
          FROM
            grp)),
        0,
        'left group disappears from leaver chat list');
SET LOCAL ROLE authenticated;
SELECT
  throws_ok(format('insert into public.messages(thread_id, sender_id, body) values (%L, %L, %L)',(
        SELECT
          id
        FROM grp), '33333333-3333-3333-3333-333333333333', 'after leaving'), '42501', 'new row violates row-level security policy for table "messages"', 'soft-deleted participant cannot insert messages');
RESET ROLE;
SELECT
  throws_ok(format('select public.leave_group(%L)',(
        SELECT
          id
        FROM grp)), '42501', 'forbidden', 'leaving twice is forbidden');
-- Remaining owner sees only active members and can still use the group.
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
      'member count and member list exclude soft-deleted participant');
SELECT
  is((
      SELECT
        in_group
      FROM
        public.get_post_group_candidates((
          SELECT
            id
          FROM target))
      WHERE
        user_id = '33333333-3333-3333-3333-333333333333'), FALSE, 'soft-deleted participant is no longer marked in group');
-- Re-adding revives the same row instead of inserting a duplicate.
SELECT
  lives_ok(format('select public.sync_post_group_members(%L, ARRAY[%L, %L]::uuid[])',(
        SELECT
          id
        FROM target), '33333333-3333-3333-3333-333333333333', '44444444-4444-4444-4444-444444444444'), 'sync re-adds left member');
SELECT
  ok((
      SELECT
        count(*) = 1
        AND bool_and(left_at IS NULL)
      FROM
        public.thread_participants
      WHERE
        thread_id =(
          SELECT
            id
          FROM
            grp)
          AND user_id = '33333333-3333-3333-3333-333333333333')
        AND (
          SELECT
            count(*)::int
          FROM
            public.thread_participants
          WHERE
            thread_id =(
              SELECT
                id
              FROM
                grp)) = 3,
            'reviving left row clears left_at without duplicating participant');
SELECT
  set_config('request.jwt.claims', '{"sub":"33333333-3333-3333-3333-333333333333"}', TRUE);
SELECT
  is((
      SELECT
        kind
      FROM
        public.get_thread((
          SELECT
            id
          FROM grp))),
      'group',
      'revived member regains group access');
SELECT
  *
FROM
  finish();
ROLLBACK;
