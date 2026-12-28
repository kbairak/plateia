begin;
create extension if not exists pgtap with schema extensions;
set local search_path = extensions, public;

select plan(7);

-- act as the seeded viewer
select set_config('request.jwt.claims', '{"sub":"22222222-2222-2222-2222-222222222222"}', true);

select ok(
  (select count(*) from public.get_deck('near', 'recent', 25, false, null)) >= 3,
  'near deck returns local open posts'
);

select ok(
  (select bool_and(not is_remote) from public.get_deck('near', 'recent', 25, false, null)),
  'near deck excludes remote posts'
);

select ok(
  (select bool_and(not nsfw) from public.get_deck('near', 'recent', 25, false, null)),
  'near deck hides NSFW by default'
);

select ok(
  (select bool_and(expires_at > now()) from public.get_deck('near', 'recent', 25, false, null)),
  'near deck excludes expired posts'
);

select ok(
  (select count(*) from public.get_deck('near', 'recent', 25, true, null))
    > (select count(*) from public.get_deck('near', 'recent', 25, false, null)),
  'the Show NSFW toggle surfaces the NSFW post'
);

select ok(
  (select bool_and(is_remote) from public.get_deck('remote', 'recent', 25, false, null)),
  'remote deck returns only remote posts'
);

select is(
  (select count(*)::int from public.get_deck('near', 'recent', 100, false, array['de'])),
  1,
  'language filter restricts the deck to the selected language'
);

select * from finish();
rollback;
