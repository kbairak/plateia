-- seeds/test.sql — the deterministic fixture the pgTAP suite is written against.
--
-- Two named users (martha / you) with hand-written posts, at fixed ids the
-- tests reference directly. Keep them exactly as they are. Small on purpose:
-- several tests assert exact deck counts for the demo viewer, who sits in
-- Exarchia, Athens.
--
-- Loaded by `npm run db:seed`. Idempotent and additive: it only ever touches
-- these two users and their posts. For a genuinely clean database, run
-- `npm run db:fresh` (reset + this seed).

do $$
declare
  author uuid := '11111111-1111-1111-1111-111111111111';
  viewer uuid := '22222222-2222-2222-2222-222222222222';
  inst   uuid := '00000000-0000-0000-0000-000000000000';
begin
  insert into auth.users (
    id, instance_id, aud, role, email, encrypted_password, email_confirmed_at,
    created_at, updated_at, raw_app_meta_data, raw_user_meta_data,
    confirmation_token, email_change, email_change_token_new, recovery_token
  ) values
    (author, inst, 'authenticated', 'authenticated', 'author@example.com',
      crypt('password123', gen_salt('bf')), now(), now(), now(),
      '{"provider":"email","providers":["email"]}'::jsonb, '{}'::jsonb, '', '', '', ''),
    (viewer, inst, 'authenticated', 'authenticated', 'viewer@example.com',
      crypt('password123', gen_salt('bf')), now(), now(), now(),
      '{"provider":"email","providers":["email"]}'::jsonb, '{}'::jsonb, '', '', '', '')
  on conflict (id) do nothing;

  insert into auth.identities (id, user_id, provider_id, identity_data, provider, last_sign_in_at, created_at, updated_at)
  values
    (gen_random_uuid(), author, author::text,
      format('{"sub":"%s","email":"author@example.com"}', author)::jsonb, 'email', now(), now(), now()),
    (gen_random_uuid(), viewer, viewer::text,
      format('{"sub":"%s","email":"viewer@example.com"}', viewer)::jsonb, 'email', now(), now(), now())
  on conflict do nothing;

  insert into public.profiles (id, handle, location, area_label, languages, verified) values
    (author, 'martha', extensions.st_point(23.7275, 37.9838)::extensions.geography, 'Εξάρχεια', array['el','en'], true),
    (viewer, 'you',    extensions.st_point(23.7300, 37.9800)::extensions.geography, 'Εξάρχεια', array['el','en'], false)
  on conflict (id) do nothing;

  -- Posts are replaced on every seed run: they have no natural unique key to
  -- conflict on, so a bare insert would duplicate rows on re-seed. Deleting the
  -- author's posts first keeps `npm run db:seed` idempotent.
  delete from public.posts where author_id = author;

  insert into public.posts (author_id, text, lang, nsfw, is_remote, area_label, location, created_at, expires_at) values
    (author, 'Έφτιαξα ένα ταψί παστίτσιο και θέλω κόσμο να το μοιραστώ. Κουδούνι: Παπαγεωργίου.',
      'el', false, false, 'Άγιος Δημήτριος', extensions.st_point(23.7400, 37.9600)::extensions.geography, now(), now() + interval '7 days'),
    (author, 'Ζητείται κάποιος με εμπειρία στην επισκευή ποδηλάτων. Προσφέρω γλυκό και μανταρίνια.',
      'el', false, false, 'Τζανακοπούλου', extensions.st_point(23.7350, 37.9900)::extensions.geography, now(), now() + interval '3 days'),
    (author, 'I am very good at reading aloud. Happy to read to people with low vision, or bedtime stories to kids.',
      'en', false, true, null, null, now(), now() + interval '14 days'),
    (author, 'Would you listen to a couple of compositions I posted to SoundCloud and tell me what you honestly think?',
      'en', false, true, null, null, now(), now() + interval '7 days'),
    (author, 'Με τον άντρα μου θέλουμε να πειραματιστούμε. Ανοιχτοί σε προτάσεις, με σεβασμό.',
      'el', true, false, 'Κέντρο', extensions.st_point(23.7280, 37.9820)::extensions.geography, now(), now() + interval '1 day'),
    (author, 'Kann jemand am Samstag beim Umzug helfen? Zwei Stunden, Kaffee und Kuchen inklusive.',
      'de', false, false, 'Zentrum', extensions.st_point(23.7500, 38.0100)::extensions.geography, now(), now() + interval '5 days'),
    (author, 'Χαρίζονται 70 δίσκοι βινυλίου ροκ και τζαζ. Θέλω να ακουστούν.',
      'el', false, false, 'Εξάρχεια', extensions.st_point(23.7320, 37.9860)::extensions.geography, now(), now() + interval '30 days'),
    (author, 'Old post that has already expired — should never appear.',
      'en', false, false, 'Εξάρχεια', extensions.st_point(23.7320, 37.9860)::extensions.geography, now() - interval '2 days', now() - interval '1 day')
  on conflict do nothing;
end $$;
