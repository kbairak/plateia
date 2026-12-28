begin;
create extension if not exists pgtap with schema extensions;
set local search_path = extensions, public;

select plan(4);

select set_config('request.jwt.claims', '{"sub":"22222222-2222-2222-2222-222222222222"}', true);

create temp table target as
  select p.id
    from public.posts p
   where p.author_id = '11111111-1111-1111-1111-111111111111'
     and p.status = 'open'
     and p.expires_at > now()
   limit 1;

select lives_ok(
  format('select public.swipe_post(%L, %L)', (select id from target), 'skipped'),
  'skip swipe succeeds'
);

select is(
  (select count(*)::int from public.swipes
    where user_id = '22222222-2222-2222-2222-222222222222' and post_id = (select id from target)),
  1,
  'skip is recorded'
);

select lives_ok(
  format('select public.undo_swipe(%L)', (select id from target)),
  'undo succeeds'
);

select is(
  (select count(*)::int from public.swipes
    where user_id = '22222222-2222-2222-2222-222222222222' and post_id = (select id from target)),
  0,
  'undo removes the swipe so the post can resurface'
);

select * from finish();
rollback;
