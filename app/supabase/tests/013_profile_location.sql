BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SET local search_path = extensions, public;
SELECT
  plan(5);
-- act as the seeded viewer
SELECT
  set_config('request.jwt.claims', '{"sub":"22222222-2222-2222-2222-222222222222"}', TRUE);
SELECT
  public.upsert_my_profile('viewer', ARRAY['en'], 23.7275, 37.9838, 'Αθήνα');
SELECT
  ok((
      SELECT
        has_location
      FROM
        public.get_my_profile()),
      'upsert with coordinates stores a pin');
SELECT
  public.upsert_my_profile('viewer', ARRAY['en'], NULL, NULL, 'Αθήνα');
SELECT
  ok((
      SELECT
        has_location
      FROM
        public.get_my_profile()),
      'same area label without coordinates keeps the existing pin');
SELECT
  public.upsert_my_profile('viewer', ARRAY['en'], NULL, NULL, 'Πειραιάς');
SELECT
  is((
      SELECT
        has_location
      FROM
        public.get_my_profile()),
      FALSE,
      'changed area label without coordinates clears the old pin');
SELECT
  is((
      SELECT
        area_label
      FROM
        public.get_my_profile()),
      'Πειραιάς',
      'changed area label is saved');
SELECT
  public.upsert_my_profile('viewer', ARRAY['en'], 23.7275, 37.9838, 'Πειραιάς');
SELECT
  ok((
      SELECT
        has_location
      FROM
        public.get_my_profile()),
      'new coordinates still replace the pin');
SELECT
  *
FROM
  finish();
ROLLBACK;
