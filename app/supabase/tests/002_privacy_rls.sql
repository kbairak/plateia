BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SET local search_path = extensions, public;
SELECT
  plan(4);
-- A signed-in user can read only their own profile row.
SET local ROLE authenticated;
SET local request.jwt.claims = '{"sub":"22222222-2222-2222-2222-222222222222"}';
SELECT
  count(*) AS other_profiles
FROM
  public.profiles
WHERE
  id <> '22222222-2222-2222-2222-222222222222';
\gset
RESET ROLE;
SELECT
  is(:other_profiles::int,
    0,
    'profile RLS hides other users rows');
-- A signed-in user cannot read other users posts directly.
SET local ROLE authenticated;
SET local request.jwt.claims = '{"sub":"22222222-2222-2222-2222-222222222222"}';
SELECT
  count(*) AS visible_posts
FROM
  public.posts;
\gset
RESET ROLE;
SELECT
  is(:visible_posts::int,
    0,
    'post RLS hides other users posts');
-- The deck RPC contract never exposes coordinates.
SELECT
  ok(position('location' IN pg_get_function_result('public.get_deck(text,text,integer,boolean,text[],integer,text)'::regprocedure)) = 0,
    'get_deck returns no location column');
-- Anonymous callers cannot execute the RPCs.
SELECT
  ok(NOT has_function_privilege('anon', 'public.get_deck(text,text,integer,boolean,text[],integer,text)', 'execute'),
    'anon cannot execute get_deck');
SELECT
  *
FROM
  finish();
ROLLBACK;
