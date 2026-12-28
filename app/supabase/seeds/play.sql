-- seeds/play.sql — bulk data for playtesting: ~300 synthetic users across 8 of
-- Greece's largest cities, plus ~500 posts. Nothing here is asserted by tests;
-- the text is filler, the handles are `user001`…`user300`.
--
-- Loaded by `npm run db:seed:play` (which also loads seeds/test.sql first, so
-- you get the demo users too). Additive and idempotent: it only ever deletes
-- and recreates the synthetic `user###@example.com` accounts.
--
-- Cities are all well over 100 km from Athens, where the demo viewer sits, so a
-- `Near me` deck for the demo users stays exactly as seeds/test.sql left it.
-- The bulk is reached via the `Remote` / `All` reach chips, or by pointing your
-- profile at one of these cities.

do $$
declare
  cities    text[] := array['Thessaloniki', 'Patras', 'Larissa', 'Heraklion', 'Volos', 'Ioannina', 'Chania', 'Rhodes'];
  city_lng  double precision[] := array[22.9444, 21.7346, 22.4132, 25.1442, 22.9500, 20.8537, 24.0180, 28.2176];
  city_lat  double precision[] := array[40.6401, 38.2466, 39.6435, 35.3387, 39.3667, 39.6650, 35.5138, 36.4349];
  langs     text[] := array['el', 'el', 'en', 'de', 'fr', 'it'];
  snippets  text[] := array[
    'Anyone free to lend a hand this week? Note #',
    'Χρειάζομαι βοήθεια με μια μετακόμιση το Σάββατο. #',
    'Offering: spare sourdough starter and a chat. #',
    'Looking for someone to proofread a short text. #',
    'Θα ήθελα παρέα για περπάτημα το απόγευμα. #',
    'Can anyone recommend a good bike repair shop? #',
    'Χαρίζονται βιβλία, παραλαβή από εδώ. #',
    'Happy to help with small DIY jobs. #',
    'Any neighbours want to split a grocery order? #',
    'Ψάχνω κάποιον να μου μάθει λίγα ισπανικά. #',
    'Want to swap plant cuttings? #',
    'Need a lift to the airport on Sunday. #'
  ];
  ttls      integer[] := array[60, 1440, 4320, 10080, 20160, 43200]; -- 1h · 1d · 3d · 7d · 14d · 30d
  n_users   integer := 300;
  n_posts   integer := 500;
  v_hash    text;
  v_id      uuid;
  v_city    integer;
  i         integer;
begin
  -- Idempotent: drop the previous synthetic users. Cascades to their profiles,
  -- posts, swipes and threads (all `on delete cascade`).
  delete from auth.users where email ~ '^user[0-9]+@example[.]com$';

  -- One bcrypt hash reused for every synthetic user — hashing 300 times would
  -- dominate the seed for no benefit.
  v_hash := crypt('password123', gen_salt('bf'));

  for i in 1..n_users loop
    v_id := ('a0000000-0000-4000-8000-' || lpad(i::text, 12, '0'))::uuid;
    v_city := ((i - 1) % array_length(cities, 1)) + 1;

    insert into auth.users (
      id, instance_id, aud, role, email, encrypted_password, email_confirmed_at,
      created_at, updated_at, raw_app_meta_data, raw_user_meta_data,
      confirmation_token, email_change, email_change_token_new, recovery_token
    ) values (
      v_id, '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated',
      'user' || lpad(i::text, 3, '0') || '@example.com', v_hash, now(), now(), now(),
      '{"provider":"email","providers":["email"]}'::jsonb, '{}'::jsonb, '', '', '', ''
    );

    insert into auth.identities (id, user_id, provider_id, identity_data, provider, last_sign_in_at, created_at, updated_at)
    values (
      gen_random_uuid(), v_id, v_id::text,
      format('{"sub":"%s","email":"user%s@example.com"}', v_id, lpad(i::text, 3, '0'))::jsonb,
      'email', now(), now(), now()
    );

    insert into public.profiles (id, handle, location, area_label, languages, verified)
    values (
      v_id,
      'user' || lpad(i::text, 3, '0'),
      extensions.st_point(
        city_lng[v_city] + ((i % 21) - 10) * 0.004,   -- scatter ~±4 km inside the city
        city_lat[v_city] + ((i % 17) - 8) * 0.004
      )::extensions.geography,
      cities[v_city],
      case when i % 3 = 0 then array['el', 'en'] else array[langs[((i - 1) % array_length(langs, 1)) + 1]] end,
      (i % 5 = 0)
    );
  end loop;

  insert into public.posts (author_id, text, lang, nsfw, is_remote, area_label, location, created_at, expires_at)
  select
    pr.id,
    snippets[1 + (n % array_length(snippets, 1))] || n::text,
    coalesce(pr.languages[1], 'el'),
    (n % 17 = 0),                                  -- ~6% NSFW
    (n % 3 = 0),                                   -- ~33% Remote
    case when n % 3 = 0 then null else pr.area_label end,
    case
      when n % 3 = 0 then null
      else extensions.st_point(
        extensions.st_x(pr.location::extensions.geometry) + ((n % 13) - 6) * 0.0035,
        extensions.st_y(pr.location::extensions.geometry) + ((n % 11) - 5) * 0.0035
      )::extensions.geography
    end,
    -- created_at is derived from expiry so every post is internally consistent
    -- (created_at = expires_at − ttl) and ~95% of them are still live. Keying
    -- creation off `now() − random age` instead would expire most of them.
    e.expires_at - make_interval(mins => t.ttl) as created_at,
    e.expires_at
  from generate_series(1, n_posts) as n
  cross join lateral (
    select ttls[1 + (n % array_length(ttls, 1))] as ttl
  ) t
  cross join lateral (
    select case
      when n % 21 = 0 then now() - make_interval(mins => (t.ttl / 4)::int)             -- ~5% already expired
      else now() + make_interval(mins => (t.ttl * (10 + (n * 7) % 90) / 100)::int)     -- live, 10–99% of TTL left
    end as expires_at
  ) e
  join public.profiles pr
    on pr.id = ('a0000000-0000-4000-8000-' || lpad((((n - 1) % n_users) + 1)::text, 12, '0'))::uuid;
end $$;
