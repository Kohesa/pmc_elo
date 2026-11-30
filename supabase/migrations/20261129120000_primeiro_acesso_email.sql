-- Primeiro acesso: confirma a identidade no Auth antes de consultar ou vincular dados privados.
CREATE OR REPLACE FUNCTION private.cadastro_identidade_auth_atual()
RETURNS TABLE(user_id uuid, telefone text, email text)
LANGUAGE sql STABLE SECURITY DEFINER
SET search_path TO pg_catalog
AS $$
  SELECT u.id, u.phone, u.email
  FROM auth.users u
  JOIN auth.sessions s ON s.user_id = u.id
  WHERE u.id = auth.uid()
    AND s.id = (auth.jwt() ->> 'session_id')::uuid
    AND (s.not_after IS NULL OR s.not_after > now())
    AND u.email_confirmed_at IS NOT NULL
    AND NULLIF(btrim(u.email), '') IS NOT NULL;
$$;

GRANT CREATE ON SCHEMA public TO private_rpc_executor;

CREATE OR REPLACE FUNCTION public.rpc_resolver_primeiro_acesso()
RETURNS text
LANGUAGE plpgsql SECURITY DEFINER
SET search_path TO pg_catalog
SET row_security TO on
AS $$
DECLARE
  v_claims jsonb := NULLIF(current_setting('request.jwt.claims', true), '')::jsonb;
  v_ident record;
  v_email text;
  v_email_hash text;
  v_cadastro private.cadastro%ROWTYPE;
  v_matches integer := 0;
  v_candidato private.cadastro%ROWTYPE;
BEGIN
  SELECT * INTO v_ident FROM private.cadastro_identidade_auth_atual();
  v_email := lower(btrim(v_ident.email));
  -- A Elo autentica participantes por e-mail. O AMR "otp" sozinho também aceita SMS.
  IF v_ident.user_id IS NULL
    OR NULLIF(btrim(v_ident.telefone), '') IS NOT NULL
    OR v_email IS DISTINCT FROM lower(btrim(v_claims ->> 'email'))
    OR NOT COALESCE((v_claims -> 'amr') @> '[{"method": "otp"}]'::jsonb, false) THEN
    RAISE EXCEPTION 'Confirme seu e-mail por código para continuar.' USING ERRCODE = '42501';
  END IF;

  PERFORM set_config('app.session_cadastro_operacao', 'true', true);
  SELECT * INTO v_cadastro FROM private.cadastro WHERE auth_user_id = v_ident.user_id;

  IF NOT FOUND THEN
    v_email_hash := private.hash_value(v_email);

    -- O hash não é único nos cadastros legados. Em caso de duplicidade,
    -- o vínculo precisa ser resolvido manualmente.
    FOR v_candidato IN
      SELECT * FROM private.cadastro
      WHERE email_hash = v_email_hash
         OR (email_hash IS NULL AND email_enc IS NOT NULL AND lower(btrim(private.decrypt_value(email_enc))) = v_email)
      ORDER BY id
      LIMIT 2
      FOR UPDATE
    LOOP
      v_matches := v_matches + 1;
      v_cadastro := v_candidato;
    END LOOP;

    IF v_matches = 0 THEN
      RETURN 'novo_cadastro';
    END IF;

    IF v_matches > 1 OR (v_cadastro.auth_user_id IS NOT NULL AND v_cadastro.auth_user_id <> v_ident.user_id) THEN
      RAISE EXCEPTION 'Não foi possível vincular seu cadastro automaticamente.' USING ERRCODE = '23505';
    END IF;

    IF v_cadastro.auth_user_id IS NULL THEN
      UPDATE private.cadastro
      SET auth_user_id = v_ident.user_id,
          email_hash = v_email_hash,
          email_verificado_em = now(),
          updated_at = now()
      WHERE id = v_cadastro.id;

      PERFORM private.registrar_auditoria_cadastro(v_cadastro.id, v_ident.user_id, 'cadastro_vinculado_primeiro_acesso', 'web');
    END IF;
  END IF;

  IF EXISTS (SELECT 1 FROM private.empresas WHERE cadastro_responsavel_id = v_cadastro.id) THEN
    RETURN 'empresa_existente';
  END IF;

  RETURN 'cadastro_existente_sem_empresa';
END;
$$;

ALTER FUNCTION public.rpc_resolver_primeiro_acesso() OWNER TO private_rpc_executor;
REVOKE ALL ON FUNCTION public.rpc_resolver_primeiro_acesso() FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.rpc_resolver_primeiro_acesso() TO authenticated;
REVOKE CREATE ON SCHEMA public FROM private_rpc_executor;

-- O formulário continua criando novos cadastros ou editando registros já vinculados.
-- Reivindicar um registro legado pertence exclusivamente à RPC de primeiro acesso.
CREATE OR REPLACE FUNCTION public.rpc_cadastro_web_salvar(p_dados jsonb)
RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER
SET search_path TO private, public, extensions, pg_catalog
SET row_security TO on
AS $$
DECLARE
  v_ident record;
  v_cadastro private.cadastro%ROWTYPE;
  v_dados jsonb;
  v_resultado jsonb;
  v_email_hash text;
  v_telefone text;
  v_empresa_telefone text;
  v_empresa_email text;
  v_responsavel_publico text;
  v_autoriza_publicacao boolean;
  v_publicar_responsavel boolean;
BEGIN
  PERFORM set_config('app.session_cadastro_operacao', 'true', true);
  SELECT * INTO v_ident FROM private.cadastro_identidade_auth_atual();
  IF v_ident.user_id IS NULL THEN
    RAISE EXCEPTION 'Autenticação por e-mail e senha é obrigatória.' USING ERRCODE = '42501';
  END IF;

  v_email_hash := private.hash_value(lower(btrim(v_ident.email)));
  IF NULLIF(regexp_replace(COALESCE(p_dados ->> 'telefone', ''), '[^0-9]', '', 'g'), '') IS NOT NULL THEN
    v_telefone := regexp_replace(p_dados ->> 'telefone', '[^0-9]', '', 'g');
    IF length(v_telefone) IN (10, 11) THEN v_telefone := '55' || v_telefone; END IF;
    IF length(v_telefone) NOT IN (12, 13) THEN RAISE EXCEPTION 'Telefone inválido.' USING ERRCODE = '22023'; END IF;
    v_telefone := '+' || v_telefone;
  END IF;

  IF NULLIF(regexp_replace(COALESCE(p_dados ->> 'empresa_telefone', ''), '[^0-9]', '', 'g'), '') IS NOT NULL THEN
    v_empresa_telefone := regexp_replace(p_dados ->> 'empresa_telefone', '[^0-9]', '', 'g');
    IF length(v_empresa_telefone) IN (10, 11) THEN v_empresa_telefone := '55' || v_empresa_telefone; END IF;
    IF length(v_empresa_telefone) NOT IN (12, 13) THEN RAISE EXCEPTION 'Telefone comercial inválido.' USING ERRCODE = '22023'; END IF;
    v_empresa_telefone := '+' || v_empresa_telefone;
  END IF;

  v_empresa_email := NULLIF(lower(btrim(p_dados ->> 'empresa_email')), '');
  IF v_empresa_email IS NOT NULL AND v_empresa_email !~ '^[^[:space:]@]+@[^[:space:]@]+\.[^[:space:]@]+$' THEN
    RAISE EXCEPTION 'E-mail comercial inválido.' USING ERRCODE = '22023';
  END IF;

  v_responsavel_publico := NULLIF(btrim(p_dados ->> 'empresa_responsavel'), '');
  IF length(COALESCE(v_responsavel_publico, '')) > 160 THEN
    RAISE EXCEPTION 'O nome do responsável público deve ter no máximo 160 caracteres.' USING ERRCODE = '22023';
  END IF;
  v_autoriza_publicacao := COALESCE((p_dados ->> 'autoriza_publicacao')::boolean, false);
  v_publicar_responsavel := v_autoriza_publicacao
    AND v_responsavel_publico IS NOT NULL
    AND COALESCE((p_dados ->> 'publicar_responsavel')::boolean, false);

  IF COALESCE((p_dados ->> 'aceita_termos')::boolean, false) IS NOT TRUE THEN
    RAISE EXCEPTION 'É necessário aceitar os documentos legais.' USING ERRCODE = '22023';
  END IF;
  IF NULLIF(btrim(p_dados ->> 'nome'), '') IS NULL
    OR NULLIF(btrim(p_dados ->> 'empresa_nome'), '') IS NULL
    OR NULLIF(btrim(p_dados ->> 'servico_nome'), '') IS NULL THEN
    RAISE EXCEPTION 'Nome, empresa e serviço são obrigatórios.' USING ERRCODE = '22023';
  END IF;

  SELECT * INTO v_cadastro
  FROM private.cadastro
  WHERE auth_user_id = v_ident.user_id
     OR email_hash = v_email_hash
     OR (email_hash IS NULL AND email_enc IS NOT NULL AND lower(btrim(private.decrypt_value(email_enc))) = lower(btrim(v_ident.email)))
  ORDER BY (auth_user_id IS NOT DISTINCT FROM v_ident.user_id) DESC, created_at, id
  LIMIT 1
  FOR UPDATE;

  v_dados := jsonb_build_object(
    'nome_preferido', NULLIF(btrim(p_dados ->> 'nome_preferido'), ''),
    'empresa_nome', btrim(p_dados ->> 'empresa_nome'),
    'empresa_responsavel', v_responsavel_publico,
    'empresa_descricao', btrim(p_dados ->> 'empresa_descricao'),
    'setor', btrim(p_dados ->> 'setor'),
    'site', NULLIF(btrim(p_dados ->> 'site'), ''),
    'instagram', NULLIF(btrim(p_dados ->> 'instagram'), ''),
    'linkedin', NULLIF(btrim(p_dados ->> 'linkedin'), ''),
    'empresa_telefone', v_empresa_telefone,
    'empresa_email', v_empresa_email,
    'servico_nome', btrim(p_dados ->> 'servico_nome'),
    'servico_descricao', btrim(p_dados ->> 'servico_descricao'),
    'problemas_resolvidos', btrim(COALESCE(p_dados ->> 'problemas_resolvidos', p_dados ->> 'servico_descricao')),
    'autoriza_publicacao', v_autoriza_publicacao,
    'publicar_responsavel', v_publicar_responsavel,
    'publicar_telefone', v_empresa_telefone IS NOT NULL
      AND COALESCE((p_dados ->> 'publicar_telefone')::boolean, false),
    'publicar_email', v_empresa_email IS NOT NULL
      AND COALESCE((p_dados ->> 'publicar_email')::boolean, false)
  );

  IF v_cadastro.id IS NULL THEN
    INSERT INTO private.cadastro (
      auth_user_id, nome, nome_preferido, tipo, status, telefone_enc, telefone_hash,
      email_enc, email_hash, origem_cadastro, etapa_cadastro, cadastro_iniciado_em,
      email_verificado_em, respostas_formulario_enc,
      termos_uso_aceito, termos_uso_aceito_em, politica_privacidade_aceita,
      politica_privacidade_aceita_em, documentos_legais_versao
    ) VALUES (
      v_ident.user_id, left(btrim(p_dados ->> 'nome'), 160), NULLIF(btrim(p_dados ->> 'nome_preferido'), ''),
      'Pessoa', 'em_andamento', CASE WHEN v_telefone IS NOT NULL THEN private.encrypt_value(v_telefone) END,
      CASE WHEN v_telefone IS NOT NULL THEN private.hash_phone_number(v_telefone) END,
      private.encrypt_value(lower(btrim(v_ident.email))), v_email_hash,
      'web', 'finalizando', now(), now(), private.encrypt_value(v_dados::text),
      true, now(), true, now(), 'elo-mvp-1'
    ) RETURNING * INTO v_cadastro;
  ELSE
    IF v_cadastro.auth_user_id IS DISTINCT FROM v_ident.user_id THEN
      RAISE EXCEPTION 'Confirme seu e-mail em Primeiro acesso para continuar.' USING ERRCODE = 'P0E01';
    END IF;
    UPDATE private.cadastro SET
      nome = left(btrim(p_dados ->> 'nome'), 160),
      nome_preferido = NULLIF(btrim(p_dados ->> 'nome_preferido'), ''),
      telefone_enc = CASE WHEN v_telefone IS NOT NULL AND telefone_enc IS NULL AND telefone_hash IS NULL THEN private.encrypt_value(v_telefone) ELSE telefone_enc END,
      telefone_hash = CASE WHEN v_telefone IS NOT NULL AND telefone_enc IS NULL AND telefone_hash IS NULL THEN private.hash_phone_number(v_telefone) ELSE telefone_hash END,
      email_enc = private.encrypt_value(lower(btrim(v_ident.email))),
      email_hash = v_email_hash,
      email_verificado_em = COALESCE(email_verificado_em, now()),
      origem_cadastro = COALESCE(origem_cadastro, 'web'),
      etapa_cadastro = 'finalizando',
      status = 'em_andamento',
      cadastro_iniciado_em = COALESCE(cadastro_iniciado_em, now()),
      respostas_formulario_enc = private.encrypt_value(v_dados::text),
      termos_uso_aceito = true,
      termos_uso_aceito_em = COALESCE(termos_uso_aceito_em, now()),
      politica_privacidade_aceita = true,
      politica_privacidade_aceita_em = COALESCE(politica_privacidade_aceita_em, now()),
      documentos_legais_versao = 'elo-mvp-1',
      updated_at = now()
    WHERE id = v_cadastro.id
    RETURNING * INTO v_cadastro;
  END IF;

  v_resultado := private.finalizar_cadastro_elo(v_cadastro.id, 'web', NULL);

  UPDATE private.empresas
  SET responsavel_publico = CASE WHEN v_publicar_responsavel THEN v_responsavel_publico END,
      publicar_responsavel = v_publicar_responsavel,
      updated_at = now()
  WHERE id = (v_resultado ->> 'empresa_id')::uuid
    AND cadastro_responsavel_id = v_cadastro.id;

  RETURN v_resultado;
END;
$$;
