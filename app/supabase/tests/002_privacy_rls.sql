begin;
create extension if not exists pgtap with schema extensions;
set local search_path = extensions, public;

select plan(4);

-- A signed-in user can read only their own profile row.
set local role authenticated;
set local request.jwt.claims = '{"sub":"22222222-2222-2222-2222-222222222222"}';
select count(*) as other_profiles
  from public.profiles
 where id <> '22222222-2222-2222-2222-222222222222';
\gset
reset role;

select is(:other_profiles::int, 0, 'profile RLS hides other users rows');

-- A signed-in user cannot read other users posts directly.
set local role authenticated;
set local request.jwt.claims = '{"sub":"22222222-2222-2222-2222-222222222222"}';
select count(*) as visible_posts from public.posts;
\gset
reset role;

select is(:visible_posts::int, 0, 'post RLS hides other users posts');

-- The deck RPC contract never exposes coordinates.
select ok(
  position(
    'location' in pg_get_function_result('public.get_deck(text,text,integer,boolean,text[],integer,text)'::regprocedure)
  ) = 0,
  'get_deck returns no location column'
);

-- Anonymous callers cannot execute the RPCs.
select ok(
  not has_function_privilege('anon', 'public.get_deck(text,text,integer,boolean,text[],integer,text)', 'execute'),
  'anon cannot execute get_deck'
);

select * from finish();
rollback;
