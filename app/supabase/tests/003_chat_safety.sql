begin;
create extension if not exists pgtap with schema extensions;
set local search_path = extensions, public;

select plan(9);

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
  'interested swipe succeeds'
);

select is(
  (select interested_count from public.posts where id = (select id from target)),
  1,
  'interested_count increments once'
);

select lives_ok(
  format('select public.swipe_post(%L, %L)', (select id from target), 'interested'),
  'duplicate interested swipe is idempotent'
);

select is(
  (select interested_count from public.posts where id = (select id from target)),
  1,
  'duplicate interested swipe does not double count'
);

select lives_ok(
  format('select public.start_chat(%L)', (select id from target)),
  'start_chat succeeds when interested'
);

select is(
  (select count(*)::int from public.threads where post_id = (select id from target)),
  1,
  'exactly one thread created'
);

select lives_ok(
  format('select public.start_chat(%L)', (select id from target)),
  'start_chat is idempotent'
);

select is(
  (select count(*)::int from public.threads where post_id = (select id from target)),
  1,
  'repeat start_chat does not create a second thread'
);

-- Three distinct reports auto-hide the post.
insert into auth.users (id, instance_id, aud, role, email, created_at, updated_at)
select gen_random_uuid(), '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated',
       'reporter' || g || '@example.com', now(), now()
  from generate_series(1, 3) g;

insert into public.reports (reporter_id, post_id, reason)
select u.id, (select id from target), 'test'
  from auth.users u
 where u.email like 'reporter%@example.com';

select ok(
  (select hidden_at is not null from public.posts where id = (select id from target))
    and (select report_count >= 3 from public.posts where id = (select id from target)),
  'three reports hide the post'
);

select * from finish();
rollback;
