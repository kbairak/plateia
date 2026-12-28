begin;
create extension if not exists pgtap with schema extensions;
set local search_path = extensions, public;

select plan(13);

-- act as the seeded viewer
select set_config('request.jwt.claims', '{"sub":"22222222-2222-2222-2222-222222222222"}', true);

-- deck: page 1 then page 2 via the last row's cursor --------------------------
create temp table p1 as
  select * from public.get_deck('near', 'recent', 25, false, null, 2, null);

select is((select count(*)::int from p1), 2, 'deck first page honors the limit');
select ok(
  (select bool_and(row_cursor is not null and row_cursor <> '') from p1),
  'deck rows carry a cursor'
);

create temp table p2 as
  select * from public.get_deck('near', 'recent', 25, false, null, 2, (
    select row_cursor from p1
    order by split_part(row_cursor, '|', 1)::numeric desc, split_part(row_cursor, '|', 2)::uuid desc
    limit 1
  ));

select is((select count(*)::int from p2), 2, 'deck second page continues past the cursor');
select is((select count(*)::int from p1 join p2 using (post_id)), 0, 'deck pages do not overlap');
select is(
  (select count(*)::int from (select post_id from p1 union select post_id from p2) u),
  4,
  'deck pages cover every eligible post'
);

-- deck, nearest sort uses the three-part (distance) cursor --------------------
create temp table n1 as
  select * from public.get_deck('near', 'nearest', 25, false, null, 2, null);

select is((select count(*)::int from n1), 2, 'nearest first page honors the limit');

create temp table n2 as
  select * from public.get_deck('near', 'nearest', 25, false, null, 2, (
    select row_cursor from n1
    order by split_part(row_cursor, '|', 1)::numeric desc,
             split_part(row_cursor, '|', 2)::numeric desc,
             split_part(row_cursor, '|', 3)::uuid desc
    limit 1
  ));

select is((select count(*)::int from n1 join n2 using (post_id)), 0, 'nearest pages do not overlap');
select is(
  (select count(*)::int from (select post_id from n1 union select post_id from n2) u),
  4,
  'nearest pages cover every eligible post'
);

-- interested: swipe three posts, then page the shortlist ----------------------
create temp table picks as
  select p.id
    from public.posts p
   where p.author_id = '11111111-1111-1111-1111-111111111111'
     and p.status = 'open'
     and p.expires_at > now()
   order by p.id
   limit 3;

select public.swipe_post(p.id, 'interested') from picks p;

select is(
  (select count(*)::int from public.get_interested(null, null)),
  3,
  'shortlist returns every interested swipe'
);
select is(
  (select count(*)::int from public.get_interested(2, null)),
  2,
  'shortlist honors the limit'
);

create temp table i2 as
  select * from public.get_interested(2, (
    select row_cursor from public.get_interested(2, null)
    order by split_part(row_cursor, '|', 1)::numeric desc, split_part(row_cursor, '|', 2)::uuid desc
    limit 1
  ));

select is((select count(*)::int from i2), 1, 'shortlist second page continues past the cursor');

select is(public.count_my_interested(), 3, 'badge count matches the shortlist size');

-- chats: open threads, send the first message, then page them ------------------
select public.start_chat(p.id) from picks p;

-- A thread only appears in the list once it carries a message.
insert into public.messages (thread_id, sender_id, body)
select t.id, '22222222-2222-2222-2222-222222222222', 'hi'
  from public.threads t;

select is((select count(*)::int from public.get_my_threads(2, null)), 2, 'chats honor the limit');

select * from finish();
rollback;
