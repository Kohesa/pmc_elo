-- O Auth mantém a alteração pendente em email_change. Só sincronizamos a
-- identidade privada após a confirmação, sem buscar vínculo por endereço.
GRANT CREATE ON SCHEMA private TO private_rpc_executor;

CREATE OR REPLACE FUNCTION private.sincronizar_email_acesso_confirmado()
RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER
SET search_path TO pg_catalog
SET row_security TO on
AS $$
DECLARE
  v_email text := lower(btrim(NEW.email));
  v_anterior text := current_setting('app.session_cadastro_operacao', true);
  v_cadastro_id uuid;
BEGIN
  PERFORM set_config('app.session_cadastro_operacao', 'true', true);
  UPDATE private.cadastro
     SET email_enc = private.encrypt_value(v_email),
         email_hash = private.hash_value(v_email),
         email_verificado_em = now(),
         updated_at = now()
   WHERE auth_user_id = NEW.id
   RETURNING id INTO v_cadastro_id;

  IF FOUND THEN
    PERFORM private.registrar_auditoria_cadastro(v_cadastro_id, NEW.id, 'email_acesso_confirmado', 'web');
  END IF;
  PERFORM set_config('app.session_cadastro_operacao', COALESCE(v_anterior, 'false'), true);
  RETURN NEW;
END;
$$;

ALTER FUNCTION private.sincronizar_email_acesso_confirmado() OWNER TO private_rpc_executor;
REVOKE ALL ON FUNCTION private.sincronizar_email_acesso_confirmado() FROM PUBLIC, anon, authenticated, service_role;
REVOKE CREATE ON SCHEMA private FROM private_rpc_executor;

DROP TRIGGER IF EXISTS elo_email_acesso_confirmado ON auth.users;
CREATE TRIGGER elo_email_acesso_confirmado
AFTER UPDATE OF email ON auth.users
FOR EACH ROW WHEN (
  OLD.email IS DISTINCT FROM NEW.email AND NEW.email_confirmed_at IS NOT NULL
  AND NULLIF(btrim(NEW.email), '') IS NOT NULL
)
EXECUTE FUNCTION private.sincronizar_email_acesso_confirmado();
