-- seeds/moderation_email_local.sql — local-only moderation email dispatch Vault config.
DO $$
DECLARE
  v_url text := 'http://host.docker.internal:54321/functions/v1/moderation-email-dispatch';
  v_secret text := 'local-dev-moderation-email-dispatch-secret';
  v_id uuid;
BEGIN
  SELECT
    id
  INTO
    v_id
  FROM
    vault.secrets
  WHERE
    name = 'moderation_email_dispatch_url';
  IF v_id IS NULL THEN
    PERFORM
      vault.create_secret(v_url, 'moderation_email_dispatch_url', 'Local moderation email dispatch URL');
  ELSE
    PERFORM
      vault.update_secret(v_id, v_url, 'moderation_email_dispatch_url', 'Local moderation email dispatch URL');
  END IF;
  v_id := NULL;
  SELECT
    id
  INTO
    v_id
  FROM
    vault.secrets
  WHERE
    name = 'moderation_email_dispatch_secret';
  IF v_id IS NULL THEN
    PERFORM
      vault.create_secret(v_secret, 'moderation_email_dispatch_secret', 'Local moderation email dispatch shared secret');
  ELSE
    PERFORM
      vault.update_secret(v_id, v_secret, 'moderation_email_dispatch_secret', 'Local moderation email dispatch shared secret');
  END IF;
END
$$;
