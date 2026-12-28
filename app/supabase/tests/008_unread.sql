begin;
create extension if not exists pgtap with schema extensions;
set local search_path = extensions, public;

select plan(6);

-- Viewer shortlists and starts a chat on the author's post.
select set_config('request.jwt.claims', '{"sub":"22222222-2222-2222-2222-222222222222"}', true);

create temp table target as
  select p.id
    from public.posts p
   where p.author_id = '11111111-1111-1111-1111-111111111111'
     and p.is_remote = false
     and p.nsfw = false
     and p.status = 'open'
     and p.expires_at > now()
   limit 1;

select public.swipe_post((select id from target), 'interested');
create temp table t as select public.start_chat((select id from target)) as id;

-- The viewer sends the first message.
insert into public.messages (thread_id, sender_id, body)
values ((select id from t), '22222222-2222-2222-2222-222222222222', 'γεια');

-- My own message is never unread to me.
select is(
  (select unread from public.get_my_threads() where post_id = (select id from target)),
  false,
  'own message is not unread to the sender'
);
select is(public.count_unread_threads(), 0, 'no unread threads for the sender');

-- The author has not opened it: unread, and it counts toward the badge.
select set_config('request.jwt.claims', '{"sub":"11111111-1111-1111-1111-111111111111"}', true);

select is(
  (select unread from public.get_my_threads() where post_id = (select id from target)),
  true,
  'an unread message marks the thread unread'
);
select is(public.count_unread_threads(), 1, 'the unread thread is counted');

-- Opening it clears the flag.
select public.mark_thread_read((select id from t));

select is(
  (select unread from public.get_my_threads() where post_id = (select id from target)),
  false,
  'marking read clears unread'
);
select is(public.count_unread_threads(), 0, 'the badge count drops to zero');

select * from finish();
rollback;
