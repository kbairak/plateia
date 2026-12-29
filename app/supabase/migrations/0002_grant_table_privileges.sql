-- Hosted projects do not inherit local auto-expose table grants. Grant only the
-- table privileges the client actually uses; RLS still filters every row.
GRANT USAGE ON SCHEMA public TO authenticated;

REVOKE ALL PRIVILEGES ON ALL TABLES IN SCHEMA public FROM anon;

REVOKE INSERT, UPDATE, DELETE, TRUNCATE, REFERENCES, TRIGGER ON ALL TABLES IN SCHEMA public FROM authenticated;

GRANT SELECT ON ALL TABLES IN SCHEMA public TO authenticated;

GRANT INSERT ON public.messages TO authenticated;
