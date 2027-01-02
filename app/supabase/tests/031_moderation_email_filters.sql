BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SET local search_path = extensions, public;
SELECT
  no_plan();
DELETE FROM public.moderation_emails;
DELETE FROM public.moderation_actions;
DELETE FROM public.report_cycles;
DELETE FROM public.moderation_allowlist;
-- Fixture users.
INSERT INTO auth.users(id, instance_id, aud, role, email, created_at, updated_at)
VALUES
  ('f9200000-0000-4000-8000-000000000001', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'filter-mod@example.com', now(), now()),
('f9200000-0000-4000-8000-000000000002', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'filter-author@example.com', now(), now()),
('f9200000-0000-4000-8000-000000000003', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'filter-rep1@example.com', now(), now());
INSERT INTO public.profiles(id, handle, languages)
VALUES
  ('f9200000-0000-4000-8000-000000000001', 'filter-mod', ARRAY['en']),
('f9200000-0000-4000-8000-000000000002', 'filter-author', ARRAY['en']),
('f9200000-0000-4000-8000-000000000003', 'filter-rep1', ARRAY['en']);
INSERT INTO public.posts(id, author_id, text, lang, nsfw, is_remote, status, expires_at, created_at)
VALUES
  ('e9200000-0000-4000-8000-000000000001', 'f9200000-0000-4000-8000-000000000002', 'Filter post 1', 'en', FALSE, TRUE, 'open', now() + INTERVAL '5 days', now() - INTERVAL '8 days'),
('e9200000-0000-4000-8000-000000000002', 'f9200000-0000-4000-8000-000000000002', 'Filter post 2', 'en', FALSE, TRUE, 'open', now() + INTERVAL '5 days', now() - INTERVAL '6 days'),
('e9200000-0000-4000-8000-000000000003', 'f9200000-0000-4000-8000-000000000002', 'Filter post 3', 'en', FALSE, TRUE, 'open', now() + INTERVAL '5 days', now() - INTERVAL '5 days'),
('e9200000-0000-4000-8000-000000000004', 'f9200000-0000-4000-8000-000000000002', 'Filter post 4', 'en', FALSE, TRUE, 'open', now() + INTERVAL '5 days', now() - INTERVAL '4 days'),
('e9200000-0000-4000-8000-000000000005', 'f9200000-0000-4000-8000-000000000002', 'Filter post 5', 'en', FALSE, TRUE, 'open', now() + INTERVAL '5 days', now() - INTERVAL '3 days'),
('e9200000-0000-4000-8000-000000000006', 'f9200000-0000-4000-8000-000000000002', 'Filter post 6', 'en', FALSE, TRUE, 'open', now() + INTERVAL '5 days', now() - INTERVAL '2 days'),
('e9200000-0000-4000-8000-000000000007', 'f9200000-0000-4000-8000-000000000002', 'Filter post 7', 'en', FALSE, TRUE, 'open', now() + INTERVAL '5 days', now() - INTERVAL '1 day');
INSERT INTO public.threads(id, kind, created_by, direct_key, created_at)
  VALUES ('b9200000-0000-4000-8000-000000000001', 'direct', 'f9200000-0000-4000-8000-000000000002', 'f9200000-0000-4000-8000-000000000002:f9200000-0000-4000-8000-000000000003', now() - INTERVAL '7 days');
INSERT INTO public.thread_participants(thread_id, user_id, role)
VALUES
  ('b9200000-0000-4000-8000-000000000001', 'f9200000-0000-4000-8000-000000000002', 'member'),
('b9200000-0000-4000-8000-000000000001', 'f9200000-0000-4000-8000-000000000003', 'member');
INSERT INTO public.messages(id, thread_id, sender_id, body, created_at)
  VALUES ('a9200000-0000-4000-8000-000000000001', 'b9200000-0000-4000-8000-000000000001', 'f9200000-0000-4000-8000-000000000002', 'Filter message', now() - INTERVAL '7 days');
INSERT INTO public.report_cycles(id, post_id, message_id, opened_at, closed_at, resolution)
VALUES
  ('c9200000-0000-4000-8000-000000000001', 'e9200000-0000-4000-8000-000000000001', NULL, now() - INTERVAL '8 days', NULL, NULL),
('c9200000-0000-4000-8000-000000000002', NULL, 'a9200000-0000-4000-8000-000000000001', now() - INTERVAL '7 days', NULL, NULL),
('c9200000-0000-4000-8000-000000000003', 'e9200000-0000-4000-8000-000000000002', NULL, now() - INTERVAL '6 days', now() - INTERVAL '6 days', 'dismissed'),
('c9200000-0000-4000-8000-000000000004', 'e9200000-0000-4000-8000-000000000003', NULL, now() - INTERVAL '5 days', now() - INTERVAL '5 days', 'actioned'),
('c9200000-0000-4000-8000-000000000005', 'e9200000-0000-4000-8000-000000000004', NULL, now() - INTERVAL '4 days', now() - INTERVAL '4 days', 'dismissed'),
('c9200000-0000-4000-8000-000000000006', 'e9200000-0000-4000-8000-000000000005', NULL, now() - INTERVAL '3 days', now() - INTERVAL '3 days', 'actioned'),
('c9200000-0000-4000-8000-000000000007', 'e9200000-0000-4000-8000-000000000006', NULL, now() - INTERVAL '2 days', NULL, NULL),
('c9200000-0000-4000-8000-000000000008', 'e9200000-0000-4000-8000-000000000007', NULL, now() - INTERVAL '1 day', now() - INTERVAL '1 day', 'actioned');
INSERT INTO public.reports(cycle_id, reporter_id, reason_code, details)
VALUES
  ('c9200000-0000-4000-8000-000000000001', 'f9200000-0000-4000-8000-000000000003', 'spam', 'open post'),
('c9200000-0000-4000-8000-000000000002', 'f9200000-0000-4000-8000-000000000003', 'spam', 'open message'),
('c9200000-0000-4000-8000-000000000003', 'f9200000-0000-4000-8000-000000000003', 'spam', 'dismissed'),
('c9200000-0000-4000-8000-000000000004', 'f9200000-0000-4000-8000-000000000003', 'spam', 'actioned'),
('c9200000-0000-4000-8000-000000000008', 'f9200000-0000-4000-8000-000000000003', 'spam', 'sending');
INSERT INTO public.moderation_allowlist(user_id)
  VALUES ('f9200000-0000-4000-8000-000000000001');
-- Outbox fixture rows: queued, accepted, failed, sending.
INSERT INTO public.moderation_emails(id, cycle_id, moderation_action_id, recipient_user_id, kind, template_key, subject, text_body, status, attempts, last_error, provider_message_id, sending_at, last_attempt_at, accepted_at)
VALUES
  ('d9200000-0000-4000-8000-000000000001', 'c9200000-0000-4000-8000-000000000002', 'e9200000-0000-4000-8000-000000000001', 'f9200000-0000-4000-8000-000000000003', 'reporter_outcome', 'cycle_actioned', 'Secret subject queued', 'Secret body text queued', 'queued', 0, NULL, NULL, NULL, NULL, NULL),
('d9200000-0000-4000-8000-000000000002', 'c9200000-0000-4000-8000-000000000004', 'e9200000-0000-4000-8000-000000000002', 'f9200000-0000-4000-8000-000000000003', 'reporter_outcome', 'cycle_dismissed', 'Secret subject accepted', 'Secret body text accepted', 'accepted', 1, NULL, 'provider-1', NULL, now() - INTERVAL '1 day', now() - INTERVAL '1 day'),
('d9200000-0000-4000-8000-000000000003', 'c9200000-0000-4000-8000-000000000005', 'e9200000-0000-4000-8000-000000000003', 'f9200000-0000-4000-8000-000000000002', 'author_action', 'post_hidden', 'Secret subject failed', 'Secret body text failed', 'failed', 2, 'provider_timeout', NULL, NULL, now() - INTERVAL '2 hours', NULL),
('d9200000-0000-4000-8000-000000000004', 'c9200000-0000-4000-8000-000000000008', 'e9200000-0000-4000-8000-000000000004', 'f9200000-0000-4000-8000-000000000003', 'reporter_outcome', 'cycle_actioned', 'Secret subject sending', 'Secret body text sending', 'sending', 1, NULL, NULL, now() - INTERVAL '1 minute', now() - INTERVAL '1 minute', NULL);
SELECT
  set_config('request.jwt.claims', '{"sub":"f9200000-0000-4000-8000-000000000001"}', TRUE);
-- Validation.
SELECT
  throws_ok($$ SELECT * FROM public.get_moderation_report_cycles(20, NULL, 'bogus') $$, '22023', 'invalid_cycle_filter', 'invalid cycle filter rejected');
SELECT
  throws_ok($$ SELECT * FROM public.get_moderation_report_cycles(20, NULL, 'all', 'bogus') $$, '22023', 'invalid_email_filter', 'invalid email filter rejected');
-- Filter results and invisible cycles.
SELECT
  ok(NOT EXISTS (
      SELECT
        1
      FROM
        public.get_moderation_report_cycles(20, NULL)
      WHERE
        CYCLE ->> 'cycle_id' = 'c9200000-0000-4000-8000-000000000006'), 'resolved cycle without reports or email excluded');
SELECT
  ok(NOT EXISTS (
      SELECT
        1
      FROM
        public.get_moderation_report_cycles(20, NULL)
      WHERE
        CYCLE ->> 'cycle_id' = 'c9200000-0000-4000-8000-000000000007'), 'open cycle without reports excluded');
SELECT
  is((
      SELECT
        array_agg(CYCLE ->> 'cycle_id')
      FROM (
        SELECT
          *
        FROM
          public.get_moderation_report_cycles(20, NULL)
        ORDER BY
          row_cursor) r),
      ARRAY['c9200000-0000-4000-8000-000000000001', 'c9200000-0000-4000-8000-000000000002'],
      'default open filter returns eligible open cycles');
SELECT
  is((
      SELECT
        count(*)::int
      FROM
        public.get_moderation_report_cycles(20, NULL, 'all', 'any')),
      6,
      'all filter includes open and resolved cycles with reports or email');
SELECT
  is((
      SELECT
        array_agg(CYCLE ->> 'cycle_id')
      FROM (
        SELECT
          *
        FROM
          public.get_moderation_report_cycles(20, NULL, 'dismissed', 'any')
        ORDER BY
          row_cursor) r),
      ARRAY['c9200000-0000-4000-8000-000000000003', 'c9200000-0000-4000-8000-000000000005'],
      'dismissed filter returns matching resolved cycles');
SELECT
  is((
      SELECT
        array_agg(CYCLE ->> 'cycle_id')
      FROM (
        SELECT
          *
        FROM
          public.get_moderation_report_cycles(20, NULL, 'actioned', 'any')
        ORDER BY
          row_cursor) r),
      ARRAY['c9200000-0000-4000-8000-000000000004', 'c9200000-0000-4000-8000-000000000008'],
      'actioned filter returns matching resolved cycles');
SELECT
  is((
      SELECT
        array_agg(CYCLE ->> 'cycle_id')
      FROM (
        SELECT
          *
        FROM
          public.get_moderation_report_cycles(20, NULL, 'all', 'attention')
        ORDER BY
          row_cursor) r),
      ARRAY['c9200000-0000-4000-8000-000000000002', 'c9200000-0000-4000-8000-000000000005', 'c9200000-0000-4000-8000-000000000008'],
      'needs attention includes queued, failed, and sending');
SELECT
  is((
      SELECT
        array_agg(CYCLE ->> 'cycle_id')
      FROM
        public.get_moderation_report_cycles(20, NULL, 'all', 'failed') r),
      ARRAY['c9200000-0000-4000-8000-000000000005'],
      'failed email filter returns failed cycle');
SELECT
  is((
      SELECT
        array_agg(CYCLE ->> 'cycle_id')
      FROM
        public.get_moderation_report_cycles(20, NULL, 'all', 'accepted') r),
      ARRAY['c9200000-0000-4000-8000-000000000004'],
      'accepted email filter returns accepted cycle');
SELECT
  is((
      SELECT
        array_agg(CYCLE ->> 'cycle_id')
      FROM (
        SELECT
          *
        FROM
          public.get_moderation_report_cycles(20, NULL, 'all', 'none')
        ORDER BY
          row_cursor) r),
      ARRAY['c9200000-0000-4000-8000-000000000001', 'c9200000-0000-4000-8000-000000000003'],
      'no emails filter returns cycles with no outbox rows');
SELECT
  is((
      SELECT
        array_agg(CYCLE ->> 'cycle_id')
      FROM
        public.get_moderation_report_cycles(20, NULL, 'open', 'attention') r),
      ARRAY['c9200000-0000-4000-8000-000000000002'],
      'combined open and needs attention filters compose');
SELECT
  is((
      SELECT
        array_agg(CYCLE ->> 'cycle_id')
      FROM
        public.get_moderation_report_cycles(20, NULL, 'dismissed', 'failed') r),
      ARRAY['c9200000-0000-4000-8000-000000000005'],
      'combined dismissed and failed filters compose');
-- Keyset pagination under filters.
CREATE TEMP TABLE filter_page1 AS
SELECT
  *
FROM
  public.get_moderation_report_cycles(2, NULL, 'all', 'any');
SELECT
  is((
      SELECT
        array_agg(CYCLE ->> 'cycle_id')
      FROM (
        SELECT
          *
        FROM
          filter_page1
        ORDER BY
          row_cursor) r),
      ARRAY['c9200000-0000-4000-8000-000000000001', 'c9200000-0000-4000-8000-000000000002'],
      'first filtered keyset page is oldest-first');
CREATE TEMP TABLE filter_page2 AS
SELECT
  *
FROM
  public.get_moderation_report_cycles(2,(
      SELECT
        row_cursor
      FROM filter_page1 ORDER BY row_cursor DESC LIMIT 1), 'all', 'any');
SELECT
  is((
      SELECT
        array_agg(CYCLE ->> 'cycle_id')
      FROM (
        SELECT
          *
        FROM
          filter_page2
        ORDER BY
          row_cursor) r),
      ARRAY['c9200000-0000-4000-8000-000000000003', 'c9200000-0000-4000-8000-000000000004'],
      'next filtered keyset page continues without overlap');
SELECT
  ok(NOT EXISTS (
      SELECT
        1
      FROM
        filter_page1 p1
        JOIN filter_page2 p2 ON p1.CYCLE ->> 'cycle_id' = p2.CYCLE ->> 'cycle_id'),
      'filtered keyset pages do not overlap');
-- Focused lookup bypasses list filters and preserves visibility.
SELECT
  is((
      SELECT
        count(*)::int
      FROM
        public.get_moderation_report_cycles(20, NULL, 'open', 'none', 'c9200000-0000-4000-8000-000000000004')),
      1,
      'focused cycle lookup bypasses list filters');
SELECT
  is((
      SELECT
        CYCLE ->> 'cycle_id'
      FROM
        public.get_moderation_report_cycles(20, NULL, 'open', 'none', 'c9200000-0000-4000-8000-000000000004')),
      'c9200000-0000-4000-8000-000000000004',
      'focused cycle returns requested visible cycle');
SELECT
  is((
      SELECT
        count(*)::int
      FROM
        public.get_moderation_report_cycles(20, NULL, 'all', 'any', 'c9200000-0000-4000-8000-000000000006')),
      0,
      'focused lookup keeps invisible resolved cycle hidden');
SELECT
  is((
      SELECT
        count(*)::int
      FROM
        public.get_moderation_report_cycles(20, NULL, 'all', 'any', 'c9200000-0000-4000-8000-000000000007')),
      0,
      'focused lookup keeps reportless open cycle hidden');
-- JSON shape and privacy.
SELECT
  ok((
      SELECT
        (CYCLE ? 'closed_at')
        AND (CYCLE ? 'resolution')
        AND CYCLE ->> 'resolution' = 'actioned'
        AND jsonb_array_length(CYCLE -> 'emails') = 1
        AND CYCLE -> 'emails' -> 0 ->> 'recipient_handle' = 'filter-rep1'
        AND CYCLE -> 'emails' -> 0 ->> 'status' = 'accepted'
        AND (CYCLE -> 'emails' -> 0 ->> 'attempts')::int = 1
        AND CYCLE -> 'emails' -> 0 ? 'last_error'
        AND CYCLE -> 'emails' -> 0 ? 'queued_at'
        AND CYCLE -> 'emails' -> 0 ? 'last_attempt_at'
        AND CYCLE -> 'emails' -> 0 ? 'accepted_at'
        AND CYCLE -> 'emails' -> 0 ? 'created_at'
      FROM
        public.get_moderation_report_cycles(20, NULL, 'all', 'any') r
      WHERE
        CYCLE ->> 'cycle_id' = 'c9200000-0000-4000-8000-000000000004'), 'cycle JSON exposes required email status fields');
SELECT
  ok((
      SELECT
        NOT (CYCLE::text LIKE '%filter-rep1@example.com%')
        AND NOT (CYCLE::text LIKE '%filter-author@example.com%')
        AND NOT (CYCLE::text LIKE '%Secret body text%')
        AND NOT (CYCLE::text LIKE '%Secret subject%')
        AND NOT (CYCLE::text LIKE '%text_body%')
        AND NOT (CYCLE::text LIKE '%recipient_email%')
        AND NOT (CYCLE::text LIKE '%actor_id%')
      FROM
        public.get_moderation_report_cycles(20, NULL, 'all', 'any') r
      WHERE
        CYCLE ->> 'cycle_id' = 'c9200000-0000-4000-8000-000000000004'
      LIMIT 1),
    'cycle JSON omits raw addresses, email bodies, and actor metadata');
SELECT
  ok((
      SELECT
        (CYCLE ->> 'report_count')::int = 0
        AND CYCLE -> 'reports' = '[]'::jsonb
        AND CYCLE ->> 'closed_at' IS NOT NULL
        AND jsonb_array_length(CYCLE -> 'emails') = 1
        AND CYCLE -> 'emails' -> 0 ->> 'status' = 'failed'
        AND CYCLE -> 'emails' -> 0 ->> 'last_error' = 'provider_timeout'
      FROM
        public.get_moderation_report_cycles(20, NULL, 'all', 'any') r
      WHERE
        CYCLE ->> 'cycle_id' = 'c9200000-0000-4000-8000-000000000005'), 'resolved cycle with email and no current reports still returns email status');
-- Deleting the target cascade-deletes the cycle; retained outbox rows do not synthesize a cycle entry.
DELETE FROM public.posts
WHERE id = 'e9200000-0000-4000-8000-000000000004';
SELECT
  ok((
      SELECT
        count(*) = 1
        AND bool_and(status = 'cancelled'
          AND subject IS NULL
          AND text_body IS NULL)
      FROM
        public.moderation_emails
      WHERE
        cycle_id = 'c9200000-0000-4000-8000-000000000005'), 'deleted cycle retains scrubbed cancelled outbox row');
SELECT
  is((
      SELECT
        count(*)::int
      FROM
        public.get_moderation_report_cycles(20, NULL, 'all', 'any')),
      5,
      'deleted cycle has no synthetic moderation list entry');
SELECT
  is((
      SELECT
        count(*)::int
      FROM
        public.get_moderation_report_cycles(20, NULL, 'all', 'any', 'c9200000-0000-4000-8000-000000000005')),
      0,
      'focused lookup of deleted cycle returns nothing');
SELECT
  *
FROM
  finish();
ROLLBACK;
