BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SET local search_path = extensions, public;
SELECT
  plan(25);
-- Extra users B, C, D all shortlist the post and start a direct chat with A.
INSERT INTO auth.users(id, instance_id, aud, role, email, created_at, updated_at)
VALUES
  ('33333333-3333-3333-3333-333333333333', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'b@example.com', now(), now()),
('44444444-4444-4444-4444-444444444444', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'c@example.com', now(), now()),
('55555555-5555-5555-5555-555555555555', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'd@example.com', now(), now());
INSERT INTO public.profiles(id, handle, languages)
VALUES
  ('33333333-3333-3333-3333-333333333333', 'babs', ARRAY['en']),
('44444444-4444-4444-4444-444444444444', 'cora', ARRAY['en']),
('55555555-5555-5555-5555-555555555555', 'dion', ARRAY['en']);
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
-- B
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
-- C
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
-- D
SELECT
  set_config('request.jwt.claims', '{"sub":"55555555-5555-5555-5555-555555555555"}', TRUE);
SELECT
  public.swipe_post((
    SELECT
      id
    FROM target), 'interested');
CREATE temp TABLE d_direct AS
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
        d_direct),
      '55555555-5555-5555-5555-555555555555',
      'D says hi');
-- Author sees all three direct-chat candidates.
SELECT
  set_config('request.jwt.claims', '{"sub":"11111111-1111-1111-1111-111111111111"}', TRUE);
SELECT
  is((
      SELECT
        count(*)::int
      FROM
        public.get_post_group_candidates((
          SELECT
            id
          FROM target))),
      3,
      'author sees three eligible group candidates');
SELECT
  ok((
      SELECT
        bool_and(NOT in_group)
      FROM
        public.get_post_group_candidates((
          SELECT
            id
          FROM target))),
      'candidates start outside the group');
-- Non-author cannot manage the group.
SELECT
  set_config('request.jwt.claims', '{"sub":"33333333-3333-3333-3333-333333333333"}', TRUE);
SELECT
  throws_ok(format('select public.sync_post_group_members(%L, ARRAY[%L]::uuid[])',(
        SELECT
          id
        FROM target), '44444444-4444-4444-4444-444444444444'), '42501', 'forbidden', 'non-author cannot sync group members');
-- Author creates a group with B and C, leaving D out.
SELECT
  set_config('request.jwt.claims', '{"sub":"11111111-1111-1111-1111-111111111111"}', TRUE);
CREATE temp TABLE grp AS
SELECT
  public.sync_post_group_members((
    SELECT
      id
    FROM target), ARRAY['33333333-3333-3333-3333-333333333333', '44444444-4444-4444-4444-444444444444']::uuid[]) AS id;
SELECT
  is((
      SELECT
        kind::text || ':' || created_by::text
      FROM
        public.threads
      WHERE
        id =(
          SELECT
            id
          FROM
            grp)),
        'group:11111111-1111-1111-1111-111111111111',
        'sync creates a group thread owned by the author');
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
            grp)),
        3,
        'group includes author, B and C');
SELECT
  is((
      SELECT
        ROLE
      FROM
        public.thread_participants
      WHERE
        thread_id =(
          SELECT
            id
          FROM
            grp)
          AND user_id = '11111111-1111-1111-1111-111111111111'),
        'owner',
        'author is the group owner');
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
        user_id = '55555555-5555-5555-5555-555555555555'), FALSE, 'candidate D is not in the group');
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
        in_group), 2, 'candidates reflect B and C membership');
-- B sends the first group message.
INSERT INTO public.messages(thread_id, sender_id, body)
  VALUES ((
      SELECT
        id
      FROM
        grp),
      '33333333-3333-3333-3333-333333333333',
      'Let us coordinate');
SELECT
  id
FROM
  grp \gset
-- Non-member D cannot read group messages or detail/list rows.
SET local ROLE authenticated;
SET local request.jwt.claims = '{"sub":"55555555-5555-5555-5555-555555555555"}';
SELECT
  count(*) AS d_group_messages
FROM
  public.messages
WHERE
  thread_id = :'id'::uuid \gset
RESET ROLE;
SELECT
  is(:d_group_messages::int,
    0,
    'RLS hides group messages from non-members');
SELECT
  set_config('request.jwt.claims', '{"sub":"55555555-5555-5555-5555-555555555555"}', TRUE);
SELECT
  throws_ok(format('select public.get_thread(%L)',(
        SELECT
          id
        FROM grp)), '42501', 'forbidden', 'non-member cannot open group thread');
SELECT
  is((
      SELECT
        count(*)::int
      FROM
        public.get_my_threads()
      WHERE
        thread_id =(
          SELECT
            id
          FROM
            grp)),
        0,
        'non-member chat list omits the group');
-- Members see the group with members and unread state.
SELECT
  set_config('request.jwt.claims', '{"sub":"11111111-1111-1111-1111-111111111111"}', TRUE);
SELECT
  ok((
      SELECT
        kind = 'group'
        AND member_count = 3
        AND unread
      FROM
        public.get_my_threads()
      WHERE
        thread_id =(
          SELECT
            id
          FROM
            grp)),
        'member chat list shows group metadata and unread');
SELECT
  set_config('request.jwt.claims', '{"sub":"33333333-3333-3333-3333-333333333333"}', TRUE);
SELECT
  ok((
      SELECT
        kind = 'group'
        AND member_count = 3
        AND NOT is_owner
        AND jsonb_array_length(members) = 3
        AND members @> '[{"handle":"martha","role":"owner"}]'::jsonb
      FROM
        public.get_thread((
          SELECT
            id
          FROM grp))),
      'member detail exposes group members');
-- Group push fans out one payload per subscribed recipient.
SELECT
  set_config('request.jwt.claims', '{"sub":"11111111-1111-1111-1111-111111111111"}', TRUE);
SELECT
  public.save_push_subscription('https://push.test/group-author', 'p256dh-ga', 'auth-ga', 'web');
SELECT
  set_config('request.jwt.claims', '{"sub":"44444444-4444-4444-4444-444444444444"}', TRUE);
SELECT
  public.save_push_subscription('https://push.test/group-c', 'p256dh-gc', 'auth-gc', 'web');
CREATE temp TABLE q_mark AS
SELECT
  COALESCE(max(id), 0) AS id
FROM
  net.http_request_queue;
INSERT INTO public.messages(thread_id, sender_id, body)
  VALUES ((
      SELECT
        id
      FROM
        grp),
      '33333333-3333-3333-3333-333333333333',
      'Group ping');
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
        2,
        'group message queues push for each subscribed recipient');
-- Author sync removes C and later adds D, reusing the same group thread.
SELECT
  set_config('request.jwt.claims', '{"sub":"11111111-1111-1111-1111-111111111111"}', TRUE);
SELECT
  public.sync_post_group_members((
    SELECT
      id
    FROM target), ARRAY['33333333-3333-3333-3333-333333333333']::uuid[]);
SELECT
  ok((
      SELECT
        count(*) FILTER (WHERE left_at IS NOT NULL) = 1
        AND count(*) FILTER (WHERE left_at IS NULL) = 0
      FROM
        public.thread_participants
      WHERE
        thread_id =(
          SELECT
            id
          FROM
            grp)
          AND user_id = '44444444-4444-4444-4444-444444444444'),
        'sync soft-deletes deselected C');
SELECT
  set_config('request.jwt.claims', '{"sub":"44444444-4444-4444-4444-444444444444"}', TRUE);
SELECT
  throws_ok(format('select public.get_thread(%L)',(
        SELECT
          id
        FROM grp)), '42501', 'forbidden', 'removed member loses group access');
SELECT
  set_config('request.jwt.claims', '{"sub":"11111111-1111-1111-1111-111111111111"}', TRUE);
SELECT
  is(public.sync_post_group_members((
      SELECT
        id
      FROM target), ARRAY['33333333-3333-3333-3333-333333333333', '55555555-5555-5555-5555-555555555555']::uuid[]),
(
      SELECT
        id
      FROM
        grp),
      'sync reuses the one group thread for the post');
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
        'author, B and D are now members');
SELECT
  set_config('request.jwt.claims', '{"sub":"55555555-5555-5555-5555-555555555555"}', TRUE);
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
      'newly added D can open the group');
-- B leaves; owner cannot leave and invalid members are rejected.
SELECT
  set_config('request.jwt.claims', '{"sub":"33333333-3333-3333-3333-333333333333"}', TRUE);
SELECT
  public.leave_group((
    SELECT
      id
    FROM grp));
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
        'member can leave a group softly');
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
      'member who left keeps frozen group read access');
SELECT
  set_config('request.jwt.claims', '{"sub":"11111111-1111-1111-1111-111111111111"}', TRUE);
SELECT
  throws_ok(format('select public.leave_group(%L)',(
        SELECT
          id
        FROM grp)), '22023', 'owner_cannot_leave', 'owner cannot leave the group');
SELECT
  throws_ok(format('select public.sync_post_group_members(%L, ARRAY[%L]::uuid[])',(
        SELECT
          id
        FROM target), '99999999-9999-9999-9999-999999999999'), '22023', 'invalid_group_member', 'ineligible member is rejected');
-- Closed posts cannot gain new members.
SELECT
  public.close_post((
    SELECT
      id
    FROM target));
SELECT
  throws_ok(format('select public.sync_post_group_members(%L, ARRAY[%L]::uuid[])',(
        SELECT
          id
        FROM target), '44444444-4444-4444-4444-444444444444'), 'P0001', 'post_unavailable', 'closed post rejects new group members');
-- Deleting the owner removes the group chat.
SELECT
  public.delete_my_account();
SELECT
  is((
      SELECT
        count(*)::int
      FROM
        public.threads
      WHERE
        id =(
          SELECT
            id
          FROM
            grp)),
        0,
        'deleting the group owner removes the group');
SELECT
  *
FROM
  finish();
ROLLBACK;
