begin;
create extension if not exists pgtap with schema extensions;
set local search_path = extensions, public;

select plan(6);

-- Browsing surfaces never transmit an author handle ---------------------------
select ok(
  position(
    'author_handle' in pg_get_function_result('public.get_deck(text,text,integer,boolean,text[],integer,text)'::regprocedure)
  ) = 0,
  'get_deck transmits no author_handle'
);

select ok(
  position(
    'author_handle' in pg_get_function_result('public.get_interested(integer,text)'::regprocedure)
  ) = 0,
  'get_interested transmits no author_handle'
);

-- Set up a thread: the viewer shortlists and starts a chat on the author's post.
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

-- Before the author replies, the handle is hidden on both chat surfaces -------
select is(
  (select other_handle from public.get_thread((select id from t))),
  null,
  'get_thread hides the handle until the other participant replies'
);

select is(
  (select other_handle from public.get_my_threads() where post_id = (select id from target)),
  null,
  'get_my_threads hides the handle until the other participant replies'
);

-- The author replies; the handle is now revealed to the viewer ----------------
insert into public.messages (thread_id, sender_id, body)
values ((select id from t), '11111111-1111-1111-1111-111111111111', 'γεια σου');

select is(
  (select other_handle from public.get_thread((select id from t))),
  'martha',
  'get_thread reveals the handle after the other participant replies'
);

select is(
  (select other_handle from public.get_my_threads() where post_id = (select id from target)),
  'martha',
  'get_my_threads reveals the handle after the other participant replies'
);

select * from finish();
rollback;
