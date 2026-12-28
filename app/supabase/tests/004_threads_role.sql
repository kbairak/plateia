begin;
create extension if not exists pgtap with schema extensions;
set local search_path = extensions, public;

select plan(7);

-- Viewer swipes interested and starts a chat on the author's post.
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

select lives_ok(
  format('select public.swipe_post(%L, %L)', (select id from target), 'interested'),
  'viewer swipes interested'
);

-- The shortlist reports whether a thread already exists for the post.
select is(
  (select thread_id from public.get_interested() where post_id = (select id from target)),
  null,
  'the shortlist shows no thread before one starts'
);

select lives_ok(
  format('select public.start_chat(%L)', (select id from target)),
  'viewer starts chat'
);

select is(
  (select thread_id from public.get_interested() where post_id = (select id from target)) is not null,
  true,
  'the shortlist exposes the thread once it exists'
);

-- Starting a chat alone must not surface the thread to either party.
select is(
  (select count(*)::int from public.get_my_threads() where post_id = (select id from target)),
  0,
  'a thread with no messages is not listed'
);

-- The first message is what starts the conversation.
insert into public.messages (thread_id, sender_id, body)
select t.id, '22222222-2222-2222-2222-222222222222', 'γεια'
  from public.threads t
 where t.post_id = (select id from target);

select is(
  (select my_role from public.get_my_threads() where post_id = (select id from target)),
  'responder',
  'viewer sees the thread as responder'
);

-- The post owner sees the same thread as author.
select set_config('request.jwt.claims', '{"sub":"11111111-1111-1111-1111-111111111111"}', true);

select is(
  (select my_role from public.get_my_threads() where post_id = (select id from target)),
  'author',
  'post owner sees the thread as author'
);

select * from finish();
rollback;
