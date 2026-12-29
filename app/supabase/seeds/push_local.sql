-- seeds/push_local.sql — local-only dispatch Vault config (URL + dev secret).
--
-- Loaded by `npm run db:seed` / `npm run db:fresh`. Never deployed: hosted Vault
-- entries are configured manually with the production URL and shared secret.
-- The local URL is reachable from the Postgres container on Docker Desktop;
-- override it if the internal Kong address is needed instead.
DO $$
DECLARE
  v_url text := 'http://host.docker.internal:54321/functions/v1/push-dispatch';
  v_secret text := 'local-dev-push-dispatch-secret';
  v_id uuid;
BEGIN
  SELECT
    id
  INTO
    v_id
  FROM
    vault.secrets
  WHERE
    name = 'push_dispatch_url';

  IF v_id IS NULL THEN
    PERFORM
      vault.create_secret(v_url, 'push_dispatch_url', 'Local web push dispatch URL');
  ELSE
    PERFORM
      vault.update_secret(v_id, v_url, 'push_dispatch_url', 'Local web push dispatch URL');
  END IF;

  v_id := NULL;

  SELECT
    id
  INTO
    v_id
  FROM
    vault.secrets
  WHERE
    name = 'push_dispatch_secret';

  IF v_id IS NULL THEN
    PERFORM
      vault.create_secret(v_secret, 'push_dispatch_secret', 'Local web push dispatch shared secret');
  ELSE
    PERFORM
      vault.update_secret(v_id, v_secret, 'push_dispatch_secret', 'Local web push dispatch shared secret');
  END IF;
END
$$;
