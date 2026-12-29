BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SET local search_path = extensions, public;
SELECT
  plan(14);
-- act as the seeded viewer
SELECT
  set_config('request.jwt.claims', '{"sub":"22222222-2222-2222-2222-222222222222"}', TRUE);
-- deck: page 1 then page 2 via the last row's cursor --------------------------
CREATE temp TABLE p1 AS
SELECT
  *
FROM
  public.get_deck('near', 'recent', 25, FALSE, NULL, 2, NULL);
SELECT
  is((
      SELECT
        count(*)::int
      FROM
        p1),
      2,
      'deck first page honors the limit');
SELECT
  ok((
      SELECT
        bool_and(row_cursor IS NOT NULL
          AND row_cursor <> '')
      FROM
        p1),
      'deck rows carry a cursor');
CREATE temp TABLE p2 AS
SELECT
  *
FROM
  public.get_deck('near', 'recent', 25, FALSE, NULL, 2,(
      SELECT
        row_cursor
      FROM p1 ORDER BY split_part(row_cursor, '|', 1)::numeric DESC, split_part(row_cursor, '|', 2)::uuid DESC LIMIT 1));
SELECT
  is((
      SELECT
        count(*)::int
      FROM
        p2),
      2,
      'deck second page continues past the cursor');
SELECT
  is((
      SELECT
        count(*)::int
      FROM
        p1
        JOIN p2 USING (post_id)), 0, 'deck pages do not overlap');
SELECT
  is((
      SELECT
        count(*)::int
      FROM (
        SELECT
          post_id
        FROM
          p1
        UNION
        SELECT
          post_id
        FROM
          p2) u),
      4,
      'deck pages cover every eligible post');
-- deck, nearest sort uses the three-part (distance) cursor --------------------
CREATE temp TABLE n1 AS
SELECT
  *
FROM
  public.get_deck('near', 'nearest', 25, FALSE, NULL, 2, NULL);
SELECT
  is((
      SELECT
        count(*)::int
      FROM
        n1),
      2,
      'nearest first page honors the limit');
CREATE temp TABLE n2 AS
SELECT
  *
FROM
  public.get_deck('near', 'nearest', 25, FALSE, NULL, 2,(
      SELECT
        row_cursor
      FROM n1 ORDER BY split_part(row_cursor, '|', 1)::numeric DESC, split_part(row_cursor, '|', 2)::numeric DESC, split_part(row_cursor, '|', 3)::uuid DESC LIMIT 1));
SELECT
  is((
      SELECT
        count(*)::int
      FROM
        n1
        JOIN n2 USING (post_id)), 0, 'nearest pages do not overlap');
SELECT
  is((
      SELECT
        count(*)::int
      FROM (
        SELECT
          post_id
        FROM
          n1
        UNION
        SELECT
          post_id
        FROM
          n2) u),
      4,
      'nearest pages cover every eligible post');
-- interested: swipe three posts, then page the shortlist ----------------------
CREATE temp TABLE picks AS
SELECT
  p.id
FROM
  public.posts p
WHERE
  p.author_id = '11111111-1111-1111-1111-111111111111'
  AND p.status = 'open'
  AND p.expires_at > now()
ORDER BY
  p.id
LIMIT 3;
SELECT
  public.swipe_post(p.id, 'interested')
FROM
  picks p;
SELECT
  is((
      SELECT
        count(*)::int
      FROM
        public.get_interested(NULL, NULL)),
      3,
      'shortlist returns every interested swipe');
SELECT
  is((
      SELECT
        count(*)::int
      FROM
        public.get_interested(2, NULL)),
      2,
      'shortlist honors the limit');
CREATE temp TABLE i2 AS
SELECT
  *
FROM
  public.get_interested(2,(
      SELECT
        row_cursor
      FROM public.get_interested(2, NULL)
  ORDER BY split_part(row_cursor, '|', 1)::numeric DESC, split_part(row_cursor, '|', 2)::uuid DESC LIMIT 1));
SELECT
  is((
      SELECT
        count(*)::int
      FROM
        i2),
      1,
      'shortlist second page continues past the cursor');
SELECT
  is(public.count_my_interested(),
    3,
    'badge count matches the shortlist size');
-- chats: open threads, send the first message, then page them ------------------
SELECT
  public.start_chat(p.id)
FROM
  picks p;
SELECT
  is(public.count_my_interested(),
    0,
    'starting chats clears the shortlist badge');
-- A thread only appears in the list once it carries a message.
INSERT INTO public.messages(thread_id, sender_id, body)
SELECT
  t.id,
  '22222222-2222-2222-2222-222222222222',
  'hi'
FROM
  public.threads t;
SELECT
  is((
      SELECT
        count(*)::int
      FROM
        public.get_my_threads(2, NULL)),
      2,
      'chats honor the limit');
SELECT
  *
FROM
  finish();
ROLLBACK;
