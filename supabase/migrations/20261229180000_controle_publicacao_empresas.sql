-- Nas indicações, aceitar somente redes conhecidas, inclusive em fichas importadas.
-- Os dados do titular continuam acessíveis somente no cadastro autenticado.
GRANT CREATE ON SCHEMA private TO private_rpc_executor;

CREATE OR REPLACE FUNCTION private.redes_sociais_elo(p_links jsonb)
RETURNS jsonb LANGUAGE sql IMMUTABLE
SET search_path TO pg_catalog
AS $$
  SELECT COALESCE(jsonb_agg(jsonb_build_object(
    'tipo', lower(rede.rotulo), 'rotulo', rede.rotulo, 'url', link ->> 'url'
  ) ORDER BY pos), '[]'::jsonb)
  FROM jsonb_array_elements(CASE WHEN jsonb_typeof(p_links) = 'array' THEN p_links ELSE '[]'::jsonb END)
       WITH ORDINALITY AS item(link, pos)
  JOIN (VALUES ('Instagram','instagram[.]com'), ('LinkedIn','linkedin[.]com'),
               ('Facebook','(facebook|fb)[.]com'), ('YouTube','(youtube[.]com|youtu[.]be)'),
               ('TikTok','tiktok[.]com')) AS rede(rotulo, dominio)
    ON (link ->> 'url') ~* ('^https?://([a-z0-9-]+[.])*' || rede.dominio || '(/[^[:space:]]*)?$');
$$;

ALTER FUNCTION private.redes_sociais_elo(jsonb) OWNER TO private_rpc_executor;
REVOKE ALL ON FUNCTION private.redes_sociais_elo(jsonb) FROM PUBLIC, anon, authenticated, service_role;
REVOKE CREATE ON SCHEMA private FROM private_rpc_executor;

CREATE OR REPLACE FUNCTION private.finalizar_cadastro_elo(
  p_cadastro_id uuid,
  p_origem text,
  p_conversation_id bigint DEFAULT NULL
) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER
SET search_path TO private, public, extensions, pg_catalog
SET row_security TO on
AS $$
DECLARE
  v_cadastro private.cadastro%ROWTYPE;
  v_dados jsonb;
  v_empresa_id uuid;
  v_servico_id uuid;
  v_publicar boolean;
  v_publicar_telefone boolean;
  v_empresa private.empresas%ROWTYPE;
  v_empresa_telefone text;
  v_links jsonb;
BEGIN
  PERFORM set_config('app.session_cadastro_operacao', 'true', true);
  SELECT * INTO v_cadastro FROM private.cadastro WHERE id = p_cadastro_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Cadastro não encontrado.' USING ERRCODE = 'P0002'; END IF;
  IF v_cadastro.auth_user_id IS NULL OR v_cadastro.email_verificado_em IS NULL THEN
    RAISE EXCEPTION 'Crie e autentique o login antes de concluir.' USING ERRCODE = '42501';
  END IF;
  IF NOT v_cadastro.termos_uso_aceito OR NOT v_cadastro.politica_privacidade_aceita THEN
    RAISE EXCEPTION 'Aceite dos documentos legais não registrado.' USING ERRCODE = '42501';
  END IF;

  v_dados := private.cadastro_json_descriptografado(v_cadastro.respostas_formulario_enc);
  v_publicar := COALESCE((v_dados ->> 'autoriza_publicacao')::boolean, false);
  v_empresa_telefone := NULLIF(btrim(v_dados ->> 'empresa_telefone'), '');
  v_publicar_telefone := v_publicar AND v_empresa_telefone IS NOT NULL
    AND COALESCE((v_dados ->> 'publicar_telefone')::boolean, false);
  -- Mesmo par empresa/serviço apresentado por rpc_meu_cadastro. O cliente não escolhe os IDs.
  SELECT * INTO v_empresa FROM private.empresas
  WHERE cadastro_responsavel_id = v_cadastro.id ORDER BY created_at, id LIMIT 1 FOR UPDATE;

  -- O site fica apenas no formulário criptografado. Não descartar outras redes importadas.
  SELECT COALESCE(jsonb_agg(link), '[]'::jsonb) INTO v_links
  FROM jsonb_array_elements(private.redes_sociais_elo(v_empresa.links_publicos)) link
  WHERE link ->> 'tipo' NOT IN ('instagram', 'linkedin');
  v_links := v_links || private.redes_sociais_elo(private.normalizar_links_publicos(
    NULL, v_dados ->> 'instagram', v_dados ->> 'linkedin'
  ));

  INSERT INTO private.empresas (
    id,
    cadastro_responsavel_id, nome, descricao_negocio, setor, cidade, estado,
    telefone_publico, email_publico, links_publicos, ativo, publicado,
    autorizado_publicacao_em, publicacao_termo_versao, origem_carga
  ) VALUES (
    COALESCE(v_empresa.id, gen_random_uuid()),
    v_cadastro.id,
    COALESCE(NULLIF(btrim(v_dados ->> 'empresa_nome'), ''), v_cadastro.nome, 'Empresa sem nome'),
    NULLIF(btrim(v_dados ->> 'empresa_descricao'), ''),
    NULLIF(btrim(v_dados ->> 'setor'), ''),
    'Blumenau', 'SC',
    CASE WHEN v_publicar AND v_publicar_telefone THEN v_empresa_telefone END,
    NULL,
    v_links,
    true, v_publicar,
    CASE WHEN v_publicar THEN now() END,
    CASE WHEN v_publicar THEN COALESCE(v_cadastro.publicacao_termo_versao, 'elo-mvp-1') END,
    p_origem
  )
  ON CONFLICT (id) DO UPDATE SET
    nome = EXCLUDED.nome,
    descricao_negocio = EXCLUDED.descricao_negocio,
    setor = EXCLUDED.setor,
    telefone_publico = EXCLUDED.telefone_publico,
    email_publico = EXCLUDED.email_publico,
    links_publicos = EXCLUDED.links_publicos,
    ativo = true,
    publicado = EXCLUDED.publicado,
    autorizado_publicacao_em = EXCLUDED.autorizado_publicacao_em,
    publicacao_termo_versao = EXCLUDED.publicacao_termo_versao,
    updated_at = now()
  WHERE empresas.cadastro_responsavel_id = v_cadastro.id
  RETURNING id INTO v_empresa_id;

  SELECT id INTO v_servico_id FROM private.cadastro_servicos
  WHERE empresa_id = v_empresa_id AND ativo ORDER BY created_at, id LIMIT 1 FOR UPDATE;

  v_servico_id := COALESCE(v_servico_id, gen_random_uuid());
  INSERT INTO private.cadastro_servicos AS atual (
    id,
    empresa_id, nome, descricao, problemas_resolvidos,
    categoria_nome, categoria_aliases, cidade, estado, status_indexacao,
    embedding, embedding_model, indexed_at, erro_indexacao,
    ativo, publicado, publicado_em, origem_carga
  ) VALUES (
    v_servico_id,
    v_empresa_id,
    COALESCE(NULLIF(btrim(v_dados ->> 'servico_nome'), ''), 'Serviço principal'),
    COALESCE(NULLIF(btrim(v_dados ->> 'servico_descricao'), ''), NULLIF(btrim(v_dados ->> 'empresa_descricao'), ''), 'Descrição pendente'),
    NULLIF(btrim(v_dados ->> 'problemas_resolvidos'), ''),
    COALESCE(NULLIF(btrim(v_dados ->> 'setor'), ''), NULLIF(btrim(v_dados ->> 'servico_nome'), ''), 'Outros serviços'),
    ARRAY[]::text[], 'Blumenau', 'SC', 'pendente',
    NULL, NULL, NULL, NULL,
    true, v_publicar, CASE WHEN v_publicar THEN now() END, p_origem
  )
  ON CONFLICT (id) DO UPDATE SET
    nome = EXCLUDED.nome,
    origem_carga = EXCLUDED.origem_carga,
    descricao = EXCLUDED.descricao,
    problemas_resolvidos = EXCLUDED.problemas_resolvidos,
    categoria_nome = EXCLUDED.categoria_nome,
    status_indexacao = 'pendente',
    tentativas_indexacao = 0,
    ultima_tentativa_indexacao = NULL,
    embedding = NULL,
    embedding_model = NULL,
    indexed_at = NULL,
    erro_indexacao = NULL,
    ativo = true,
    publicado = EXCLUDED.publicado,
    publicado_em = EXCLUDED.publicado_em,
    updated_at = now()
  -- Trocar somente contatos não exige gerar o vetor novamente.
  WHERE atual.empresa_id = v_empresa_id AND (
        (atual.nome, atual.descricao, atual.problemas_resolvidos, atual.categoria_nome, atual.publicado)
        IS DISTINCT FROM (EXCLUDED.nome, EXCLUDED.descricao, EXCLUDED.problemas_resolvidos,
                          EXCLUDED.categoria_nome, EXCLUDED.publicado)
     OR v_empresa.nome IS DISTINCT FROM (v_dados ->> 'empresa_nome')
     OR v_empresa.descricao_negocio IS DISTINCT FROM NULLIF(btrim(v_dados ->> 'empresa_descricao'), '')
     OR atual.status_indexacao = 'erro');

  UPDATE private.cadastro
     SET status = 'aprovado', etapa_cadastro = 'concluido', cadastro_concluido_em = now(),
         origem_cadastro = COALESCE(origem_cadastro, p_origem),
         autoriza_publicacao = v_publicar,
         autoriza_publicacao_em = CASE WHEN v_publicar THEN now() END,
         publicacao_termo_versao = CASE WHEN v_publicar THEN COALESCE(publicacao_termo_versao, 'elo-mvp-1') END,
         publicar_telefone = v_publicar_telefone,
         publicar_email = false,
         updated_at = now()
   WHERE id = v_cadastro.id;

  PERFORM private.registrar_auditoria_cadastro(
    v_cadastro.id, v_cadastro.auth_user_id, 'cadastro_concluido', p_origem,
    p_conversation_id, jsonb_build_object('empresa_id', v_empresa_id, 'servico_id', v_servico_id)
  );
  RETURN jsonb_build_object('cadastro_id', v_cadastro.id, 'empresa_id', v_empresa_id, 'servico_id', v_servico_id);
END;
$$;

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
    'publicar_telefone', v_autoriza_publicacao AND v_empresa_telefone IS NOT NULL
      AND COALESCE((p_dados ->> 'publicar_telefone')::boolean, false)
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

CREATE OR REPLACE FUNCTION public.rpc_meu_cadastro()
RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER
SET search_path TO private, public, pg_catalog
SET row_security TO on
AS $$
DECLARE
  v_ident record;
  v_cadastro private.cadastro%ROWTYPE;
  v_empresa private.empresas%ROWTYPE;
  v_dados jsonb;
BEGIN
  PERFORM set_config('app.session_cadastro_operacao', 'true', true);
  SELECT * INTO v_ident FROM private.cadastro_identidade_auth_atual();
  IF v_ident.user_id IS NULL THEN
    RAISE EXCEPTION 'Autenticação por e-mail e senha é obrigatória.' USING ERRCODE = '42501';
  END IF;
  SELECT * INTO v_cadastro FROM private.cadastro WHERE auth_user_id = v_ident.user_id LIMIT 1;
  IF v_cadastro.id IS NULL THEN RETURN jsonb_build_object('cadastrado', false); END IF;
  SELECT * INTO v_empresa FROM private.empresas WHERE cadastro_responsavel_id = v_cadastro.id ORDER BY created_at, id LIMIT 1;
  v_dados := private.cadastro_json_descriptografado(v_cadastro.respostas_formulario_enc);

  RETURN jsonb_build_object(
    'cadastrado', true,
    'cadastro', jsonb_build_object(
      'id', v_cadastro.id,
      'nome', v_cadastro.nome,
      'nome_preferido', v_cadastro.nome_preferido,
      'email', private.decrypt_value(v_cadastro.email_enc),
      'telefone', private.decrypt_value(v_cadastro.telefone_enc),
      'status', v_cadastro.status,
      'etapa', v_cadastro.etapa_cadastro
    ),
    'empresa', CASE WHEN v_empresa.id IS NULL THEN NULL ELSE jsonb_build_object(
      'id', v_empresa.id,
      'nome', v_empresa.nome,
      'responsavel_contato', NULLIF(btrim(v_dados ->> 'empresa_responsavel'), ''),
      'responsavel_publico', CASE WHEN v_empresa.publicar_responsavel THEN v_empresa.responsavel_publico END,
      'publicar_responsavel', v_empresa.publicar_responsavel,
      'descricao_negocio', v_empresa.descricao_negocio,
      'setor', v_empresa.setor,
      'telefone_publico', v_empresa.telefone_publico,
      'site', COALESCE(v_dados ->> 'site', (SELECT l ->> 'url'
        FROM jsonb_array_elements(v_empresa.links_publicos) l WHERE l ->> 'tipo' = 'site'
          AND private.redes_sociais_elo(jsonb_build_array(l)) = '[]'::jsonb LIMIT 1)),
      'instagram', v_dados ->> 'instagram',
      'linkedin', v_dados ->> 'linkedin',
      'links_publicos', private.redes_sociais_elo(v_empresa.links_publicos),
      'telefone_contato', COALESCE(NULLIF(btrim(v_dados ->> 'empresa_telefone'), ''), v_empresa.telefone_publico),
      'email_contato', COALESCE(NULLIF(btrim(v_dados ->> 'empresa_email'), ''), v_empresa.email_publico),
      'publicado', v_empresa.publicado
    ) END,
    'servicos', COALESCE((
      SELECT jsonb_agg(jsonb_build_object(
        'id', cs.id,
        'nome', cs.nome,
        'descricao', cs.descricao,
        'problemas_resolvidos', cs.problemas_resolvidos,
        'categoria_nome', cs.categoria_nome,
        'publicado', cs.publicado,
        'status_indexacao', cs.status_indexacao
      ) ORDER BY cs.created_at, cs.id)
      FROM private.cadastro_servicos cs
      WHERE cs.empresa_id = v_empresa.id AND cs.ativo
    ), '[]'::jsonb)
  );
END;
$$;

-- O campo email permanece nulo para compatibilidade com o contrato S2S.

CREATE OR REPLACE FUNCTION public.rpc_buscar_candidatos_servicos_s2s(
  p_wa_user_id text,
  p_consulta text,
  p_embedding_pergunta extensions.vector(384) DEFAULT NULL,
  p_limite integer DEFAULT 30,
  p_sessao_token text DEFAULT NULL,
  p_token_s2s text DEFAULT NULL
) RETURNS TABLE (
  empresa_id uuid,
  servico_id uuid,
  empresa text,
  responsavel_publico text,
  servico text,
  categoria text,
  descricao_negocio text,
  descricao text,
  problemas_resolvidos text,
  especialidades text[],
  cidade text,
  estado text,
  telefone text,
  email text,
  links_publicos jsonb,
  score_recuperacao double precision,
  rank_lexical integer,
  rank_semantico integer,
  score_lexical double precision,
  score_semantico double precision,
  empresa_criada_em timestamptz
)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'private', 'public', 'extensions'
SET row_security TO 'on'
AS $$
DECLARE
  v_consulta text := NULLIF(btrim(p_consulta), '');
  v_limite integer := COALESCE(p_limite, 30);
  v_pool integer;
BEGIN
  PERFORM private.validar_token_s2s(p_token_s2s, 'buscar_contexto_ia');
  PERFORM private.validar_sessao_wa_s2s(p_wa_user_id, p_sessao_token);
  IF v_consulta IS NULL THEN RAISE EXCEPTION 'Campo obrigatorio ausente: consulta.' USING ERRCODE = '23502'; END IF;
  IF v_limite < 1 OR v_limite > 50 THEN RAISE EXCEPTION 'Parametro invalido: limite deve estar entre 1 e 50.' USING ERRCODE = '22023'; END IF;

  v_pool := LEAST(GREATEST(v_limite * 3, 30), 100);
  PERFORM set_config('app.session_pesquisa_empresarios', 'true', true);

  RETURN QUERY
  WITH elegiveis AS MATERIALIZED (
    SELECT
      e.id AS empresa_id,
      cs.id AS servico_id,
      e.nome AS empresa,
      CASE WHEN e.publicar_responsavel THEN e.responsavel_publico END AS responsavel_publico,
      cs.nome AS servico,
      cs.categoria_nome AS categoria,
      e.descricao_negocio,
      cs.descricao,
      cs.problemas_resolvidos,
      cs.especialidades,
      COALESCE(cs.cidade, e.cidade) AS cidade,
      COALESCE(cs.estado, e.estado) AS estado,
      e.telefone_publico AS telefone,
      NULL::text AS email,
      private.redes_sociais_elo(e.links_publicos) AS links_publicos,
      e.created_at AS empresa_criada_em,
      cs.documento_fts,
      cs.embedding
    FROM private.empresas e
    INNER JOIN private.cadastro_servicos cs ON cs.empresa_id = e.id
    WHERE e.ativo AND e.publicado AND e.autorizado_publicacao_em IS NOT NULL
      AND cs.ativo AND cs.publicado AND cs.status_indexacao = 'indexado'
  ),
  parametros AS (
    SELECT websearch_to_tsquery('portuguese', v_consulta) AS consulta_fts
  ),
  lexical_base AS MATERIALIZED (
    SELECT e.servico_id,
      ts_rank_cd(e.documento_fts, p.consulta_fts, 32)::double precision AS score_lexical
    FROM elegiveis e CROSS JOIN parametros p
    WHERE e.documento_fts @@ p.consulta_fts
    ORDER BY score_lexical DESC, e.servico_id
    LIMIT v_pool
  ),
  lexicais AS (
    SELECT lb.servico_id,
      (row_number() OVER (ORDER BY lb.score_lexical DESC, lb.servico_id))::integer AS rank_lexical,
      lb.score_lexical
    FROM lexical_base lb
  ),
  semantico_base AS MATERIALIZED (
    SELECT e.servico_id,
      greatest(0::double precision, least(1::double precision, 1 - (e.embedding <=> p_embedding_pergunta))) AS score_semantico
    FROM elegiveis e
    WHERE p_embedding_pergunta IS NOT NULL AND e.embedding IS NOT NULL
    ORDER BY e.embedding <=> p_embedding_pergunta, e.servico_id
    LIMIT v_pool
  ),
  semanticos AS (
    SELECT sb.servico_id,
      (row_number() OVER (ORDER BY sb.score_semantico DESC, sb.servico_id))::integer AS rank_semantico,
      sb.score_semantico
    FROM semantico_base sb
  ),
  ids AS (
    SELECT l.servico_id FROM lexicais l
    UNION
    SELECT s.servico_id FROM semanticos s
  ),
  fusionados AS (
    SELECT ids.servico_id, l.rank_lexical, s.rank_semantico,
      COALESCE(l.score_lexical, 0::double precision) AS score_lexical,
      COALESCE(s.score_semantico, 0::double precision) AS score_semantico,
      (CASE WHEN l.rank_lexical IS NULL THEN 0 ELSE 1::double precision / (60 + l.rank_lexical) END
       + CASE WHEN s.rank_semantico IS NULL THEN 0 ELSE 1::double precision / (60 + s.rank_semantico) END) AS score_recuperacao
    FROM ids
    LEFT JOIN lexicais l ON l.servico_id = ids.servico_id
    LEFT JOIN semanticos s ON s.servico_id = ids.servico_id
  )
  SELECT e.empresa_id, e.servico_id, e.empresa, e.responsavel_publico, e.servico, e.categoria,
    e.descricao_negocio, e.descricao, e.problemas_resolvidos, e.especialidades,
    e.cidade, e.estado, e.telefone, e.email, e.links_publicos,
    f.score_recuperacao, f.rank_lexical, f.rank_semantico,
    f.score_lexical, f.score_semantico, e.empresa_criada_em
  FROM fusionados f
  INNER JOIN elegiveis e ON e.servico_id = f.servico_id
  ORDER BY f.score_recuperacao DESC, f.score_semantico DESC,
    f.score_lexical DESC, e.empresa_criada_em ASC, e.servico_id
  LIMIT v_limite;
END;
$$;

CREATE OR REPLACE FUNCTION public.rpc_validar_empresarios_publicados_s2s(
  p_wa_user_id text,
  p_servico_ids uuid[],
  p_sessao_token text,
  p_token_s2s text
) RETURNS TABLE (
  empresa_id uuid,
  servico_id uuid,
  empresa text,
  responsavel_publico text,
  servico text,
  categoria text,
  descricao_negocio text,
  descricao text,
  problemas_resolvidos text,
  especialidades text[],
  cidade text,
  estado text,
  telefone text,
  email text,
  links_publicos jsonb,
  empresa_criada_em timestamptz
)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'private', 'public'
SET row_security TO 'on'
AS $$
BEGIN
  PERFORM private.validar_token_s2s(p_token_s2s, 'buscar_contexto_ia');
  PERFORM private.validar_sessao_wa_s2s(p_wa_user_id, p_sessao_token);
  PERFORM set_config('app.session_pesquisa_empresarios', 'true', true);

  RETURN QUERY
  SELECT e.id, cs.id, e.nome,
    CASE WHEN e.publicar_responsavel THEN e.responsavel_publico END,
    cs.nome, cs.categoria_nome,
    e.descricao_negocio, cs.descricao, cs.problemas_resolvidos, cs.especialidades,
    COALESCE(cs.cidade, e.cidade), COALESCE(cs.estado, e.estado),
    e.telefone_publico, NULL::text, private.redes_sociais_elo(e.links_publicos), e.created_at
  FROM private.empresas e
  INNER JOIN private.cadastro_servicos cs ON cs.empresa_id = e.id
  WHERE cs.id = ANY(COALESCE(p_servico_ids, '{}'::uuid[]))
    AND e.ativo AND e.publicado AND e.autorizado_publicacao_em IS NOT NULL
    AND cs.ativo AND cs.publicado AND cs.status_indexacao = 'indexado';
END;
$$;
