BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SET local search_path = extensions, public;
SELECT
  plan(26);
-- RPC lifecycle: upsert by endpoint, refresh last_seen, delete scoped to caller.
SELECT
  set_config('request.jwt.claims', '{"sub":"22222222-2222-2222-2222-222222222222"}', TRUE);
SELECT
  public.save_push_subscription('https://push.test/upsert', 'p256dh-1', 'auth-1', 'web');
UPDATE
  public.push_subscriptions
SET
  last_seen = now() - INTERVAL '2 days'
WHERE
  endpoint = 'https://push.test/upsert';
SELECT
  public.save_push_subscription('https://push.test/upsert', 'p256dh-2', 'auth-2', 'web');
SELECT
  is((
      SELECT
        count(*)::int
      FROM
        public.push_subscriptions
      WHERE
        endpoint = 'https://push.test/upsert'), 1, 'save upserts by endpoint');
SELECT
  ok((
      SELECT
        p256dh = 'p256dh-2'
        AND last_seen > now() - INTERVAL '1 minute'
      FROM
        public.push_subscriptions
      WHERE
        endpoint = 'https://push.test/upsert'), 'save refreshes keys and last_seen');
SELECT
  public.save_push_subscription('https://push.test/scoped', 'p256dh-s', 'auth-s', 'web');
SELECT
  set_config('request.jwt.claims', '{"sub":"11111111-1111-1111-1111-111111111111"}', TRUE);
SELECT
  public.delete_push_subscription('https://push.test/scoped');
SELECT
  is((
      SELECT
        count(*)::int
      FROM
        public.push_subscriptions
      WHERE
        endpoint = 'https://push.test/scoped'), 1, 'delete is scoped to the caller');
SELECT
  set_config('request.jwt.claims', '{"sub":"22222222-2222-2222-2222-222222222222"}', TRUE);
SELECT
  public.delete_push_subscription('https://push.test/scoped');
SELECT
  is((
      SELECT
        count(*)::int
      FROM
        public.push_subscriptions
      WHERE
        endpoint = 'https://push.test/scoped'), 0, 'owner can delete their endpoint');
-- Fixture users, one thread, two recipient devices and one sender device.
SELECT
  set_config('request.jwt.claims', '{"sub":"11111111-1111-1111-1111-111111111111"}', TRUE);
SELECT
  public.save_push_subscription('https://push.test/author-a', 'p256dh-a', 'auth-a', 'web');
SELECT
  public.save_push_subscription('https://push.test/author-b', 'p256dh-b', 'auth-b', 'web');
SELECT
  set_config('request.jwt.claims', '{"sub":"22222222-2222-2222-2222-222222222222"}', TRUE);
SELECT
  public.save_push_subscription('https://push.test/viewer', 'p256dh-v', 'auth-v', 'web');
INSERT INTO public.threads(participant_a, participant_b)
  VALUES ('11111111-1111-1111-1111-111111111111', '22222222-2222-2222-2222-222222222222');
CREATE temp TABLE thread_fixture AS
SELECT
  t.id
FROM
  public.threads t
WHERE
  t.participant_a = '11111111-1111-1111-1111-111111111111'
  AND t.participant_b = '22222222-2222-2222-2222-222222222222'
LIMIT 1;
CREATE temp TABLE q_mark AS
SELECT
  COALESCE(max(id), 0) AS id
FROM
  net.http_request_queue;
-- Viewer sends a long message to the author (recipient).
INSERT INTO public.messages(thread_id, sender_id, body)
  VALUES ((
      SELECT
        id
      FROM
        thread_fixture),
      '22222222-2222-2222-2222-222222222222',
      repeat('x', 160));
CREATE temp TABLE queued AS
SELECT
  q.id,
  convert_from(q.body, 'UTF8')::jsonb AS payload,
  q.headers
FROM
  net.http_request_queue q
WHERE
  q.id >(
    SELECT
      id
    FROM
      q_mark)
ORDER BY
  q.id DESC
LIMIT 1;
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
        'message insert queues exactly one dispatch');
SELECT
  is((
      SELECT
        payload ->> 'thread_id'
      FROM
        queued),
(
        SELECT
          id::text
        FROM
          thread_fixture),
        'payload carries thread id');
SELECT
  is((
      SELECT
        payload ->> 'sender_handle'
      FROM
        queued),
      'you',
      'payload carries sender handle');
SELECT
  is((
      SELECT
        payload ->> 'body'
      FROM
        queued),
      repeat('x', 140),
      'payload truncates body to 140 chars');
SELECT
  is((
      SELECT
        (payload ->> 'unread_count')::int
      FROM
        queued),
      1,
      'payload carries unread-thread count');
SELECT
  is((
      SELECT
        jsonb_array_length(payload -> 'subscriptions')::int
      FROM
        queued),
      2,
      'payload has all recipient devices');
SELECT
  ok((
      SELECT
        EXISTS (
          SELECT
            1
          FROM
            jsonb_array_elements(payload -> 'subscriptions') e
          WHERE
            e ->> 'endpoint' = 'https://push.test/author-a')
        FROM
          queued),
        'payload includes recipient device A');
SELECT
  ok((
      SELECT
        EXISTS (
          SELECT
            1
          FROM
            jsonb_array_elements(payload -> 'subscriptions') e
          WHERE
            e ->> 'endpoint' = 'https://push.test/author-b')
        FROM
          queued),
        'payload includes recipient device B');
SELECT
  ok((
      SELECT
        NOT EXISTS (
          SELECT
            1
          FROM
            jsonb_array_elements(payload -> 'subscriptions') e
          WHERE
            e ->> 'endpoint' = 'https://push.test/viewer')
        FROM
          queued),
        'payload excludes sender subscription');
SELECT
  ok((
      SELECT
        EXISTS (
          SELECT
            1
          FROM
            jsonb_array_elements(payload -> 'subscriptions') e
          WHERE
            e ->> 'endpoint' = 'https://push.test/author-a'
            AND e -> 'keys' ->> 'p256dh' = 'p256dh-a'
            AND e -> 'keys' ->> 'auth' = 'auth-a')
        FROM
          queued),
        'payload preserves subscription keys');
SELECT
  is((
      SELECT
        headers ->> 'x-push-secret'
      FROM
        queued),
      'local-dev-push-dispatch-secret',
      'dispatch carries shared secret header');
SELECT
  set_config('request.jwt.claims', '{"sub":"11111111-1111-1111-1111-111111111111"}', TRUE);
SELECT
  is(public.count_unread_threads(),
(
      SELECT
        (payload ->> 'unread_count')::int
      FROM
        queued),
      'payload unread count matches count_unread_threads');
-- Stale subscriptions are ignored.
UPDATE
  public.push_subscriptions
SET
  last_seen = now() - INTERVAL '31 days'
WHERE
  user_id = '11111111-1111-1111-1111-111111111111';
UPDATE
  q_mark
SET
  id =(
    SELECT
      COALESCE(max(id), 0)
    FROM
      net.http_request_queue);
INSERT INTO public.messages(thread_id, sender_id, body)
  VALUES ((
      SELECT
        id
      FROM
        thread_fixture),
      '22222222-2222-2222-2222-222222222222',
      'stale');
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
        0,
        'stale subscriptions queue nothing');
-- Fresh subscriptions but a block either way queue nothing.
UPDATE
  public.push_subscriptions
SET
  last_seen = now()
WHERE
  user_id = '11111111-1111-1111-1111-111111111111';
INSERT INTO public.blocks(blocker_id, blocked_id)
  VALUES ('11111111-1111-1111-1111-111111111111', '22222222-2222-2222-2222-222222222222');
UPDATE
  q_mark
SET
  id =(
    SELECT
      COALESCE(max(id), 0)
    FROM
      net.http_request_queue);
INSERT INTO public.messages(thread_id, sender_id, body)
  VALUES ((
      SELECT
        id
      FROM
        thread_fixture),
      '22222222-2222-2222-2222-222222222222',
      'blocked');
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
        0,
        'blocked thread queues nothing');
DELETE FROM public.blocks
WHERE blocker_id = '11111111-1111-1111-1111-111111111111'
  AND blocked_id = '22222222-2222-2222-2222-222222222222';
-- No subscription queues nothing.
DELETE FROM public.push_subscriptions
WHERE user_id = '11111111-1111-1111-1111-111111111111';
UPDATE
  q_mark
SET
  id =(
    SELECT
      COALESCE(max(id), 0)
    FROM
      net.http_request_queue);
INSERT INTO public.messages(thread_id, sender_id, body)
  VALUES ((
      SELECT
        id
      FROM
        thread_fixture),
      '22222222-2222-2222-2222-222222222222',
      'no subscription');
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
        0,
        'no subscription queues nothing');
-- Prune removes only stale rows.
SELECT
  set_config('request.jwt.claims', '{"sub":"22222222-2222-2222-2222-222222222222"}', TRUE);
SELECT
  public.save_push_subscription('https://push.test/fresh', 'p256dh-f', 'auth-f', 'web');
INSERT INTO public.push_subscriptions(user_id, endpoint, p256dh, auth, last_seen)
  VALUES ('22222222-2222-2222-2222-222222222222', 'https://push.test/stale-prune', 'p256dh-p', 'auth-p', now() - INTERVAL '31 days');
SELECT
  public.prune_push_subscriptions();
SELECT
  is((
      SELECT
        count(*)::int
      FROM
        public.push_subscriptions
      WHERE
        endpoint = 'https://push.test/stale-prune'), 0, 'prune removes stale subscriptions');
SELECT
  is((
      SELECT
        count(*)::int
      FROM
        public.push_subscriptions
      WHERE
        endpoint = 'https://push.test/fresh'), 1, 'prune keeps fresh subscriptions');
-- RLS/ACL: table has no policies and no client table grants; RPCs are auth-only.
SELECT
  is(has_table_privilege('authenticated', 'public.push_subscriptions', 'SELECT'),
    FALSE,
    'authenticated has no direct table select privilege');
SELECT
  ok(has_function_privilege('authenticated', 'public.save_push_subscription(text,text,text,text)', 'EXECUTE'),
    'authenticated can execute save RPC');
SELECT
  ok(has_function_privilege('authenticated', 'public.delete_push_subscription(text)', 'EXECUTE'),
    'authenticated can execute delete RPC');
SELECT
  is(has_function_privilege('authenticated', 'public._unread_thread_count_for(uuid)', 'EXECUTE'),
    FALSE,
    'internal unread helper is not client-executable');
SELECT
  is((
      SELECT
        count(*)::int
      FROM
        pg_policies
      WHERE
        schemaname = 'public'
        AND tablename = 'push_subscriptions'),
      0,
      'push_subscriptions has no RLS policies');
SELECT
  *
FROM
  finish();
ROLLBACK;
