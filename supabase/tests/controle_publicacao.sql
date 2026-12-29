\set ON_ERROR_STOP on
-- Somente na base local. O ROLLBACK também desfaz a fila do pg_net antes do envio.
BEGIN;
SET LOCAL plpgsql.check_asserts = on;
-- Permitir a verificação do disparo mesmo em uma instalação local sem integração.
SELECT vault.create_secret('https://example.invalid/indexar','n8n_indexacao_servicos_webhook_url')
WHERE NOT EXISTS (SELECT FROM vault.secrets WHERE name='n8n_indexacao_servicos_webhook_url');
SELECT vault.create_secret('somente-local','n8n_base_conhecimento_auth')
WHERE NOT EXISTS (SELECT FROM vault.secrets WHERE name='n8n_base_conhecimento_auth');
INSERT INTO auth.users (id, email, email_confirmed_at)
VALUES ('08000000-0000-4000-8000-000000000001','us08a@example.com',now()),
       ('08000000-0000-4000-8000-000000000002','us08b@example.com',now());
INSERT INTO auth.sessions (id,user_id) SELECT id,id FROM auth.users WHERE email IN ('us08a@example.com','us08b@example.com');
INSERT INTO private.credenciais_s2s (client_id,client_secret_hash,ativo)
VALUES ('teste-us08', extensions.crypt('somente-local',extensions.gen_salt('bf')),true);

CREATE FUNCTION pg_temp.token(escopo text) RETURNS text LANGUAGE sql AS $$
  SELECT public.rpc_autenticar_s2s('teste-us08','somente-local',escopo);
$$;
CREATE FUNCTION pg_temp.indexar(id uuid, trecho text) RETURNS void LANGUAGE plpgsql AS $$
DECLARE
  conteudo text;
BEGIN
  SELECT descricao_busca INTO conteudo FROM public.rpc_reservar_servicos_indexacao_pendentes_s2s(
    pg_temp.token('processar_base_conhecimento'),100) WHERE servico_id=id;
  ASSERT conteudo IS NOT NULL AND strpos(conteudo,trecho)>0, 'Serviço ausente ou desatualizado na fila';
  ASSERT conteudo NOT LIKE '%@%' AND conteudo NOT LIKE '%privado.example%', 'Contatos no texto de indexação';
  PERFORM public.rpc_salvar_indices_servicos_lote_s2s(pg_temp.token('processar_base_conhecimento'),
    jsonb_build_array(jsonb_build_object('servico_id',id,'descricao_busca',conteudo,'embedding',array_fill(0.01, ARRAY[384]))));
END;
$$;

DO $$
DECLARE
  titular text := '{"sub":"08000000-0000-4000-8000-000000000001","session_id":"08000000-0000-4000-8000-000000000001","email":"us08a@example.com","amr":[{"method":"password"}]}';
  outro text := replace(replace(titular,'000001','000002'),'us08a','us08b');
  dados jsonb := '{"nome":"Teste Elo","empresa_nome":"Empresa US08","empresa_descricao":"Reparos","setor":"Oficina","servico_nome":"Zetapublicacao","servico_descricao":"Mecânica","telefone":"47988881111","empresa_responsavel":"Ana","empresa_email":"comercial@example.com","site":"https://privado.example","instagram":"@perfil","linkedin":"https://www.linkedin.com/company/elo","aceita_termos":true,"publicar_email":true,"publicar_telefone":true,"publicar_responsavel":true}';
  salvo jsonb;
  perfil jsonb;
  sid uuid;
  sessao text;
  canal text := 'chatwoot_teste_publicacao';
  item record;
BEGIN
  SET LOCAL ROLE authenticated;
  PERFORM set_config('request.jwt.claims',titular,true);
  salvo := public.rpc_cadastro_web_salvar(dados);
  sid := (salvo->>'servico_id')::uuid;
  perfil := public.rpc_meu_cadastro();
  ASSERT perfil #>> '{empresa,publicado}' = 'false' AND perfil #>> '{empresa,telefone_publico}' IS NULL
    AND perfil #>> '{empresa,responsavel_publico}' IS NULL, 'Publicou sem autorização';
  SET LOCAL ROLE service_role;
  sessao := public.rpc_set_contexto_sessao(pg_temp.token('set_contexto'),canal,NULL);
  ASSERT NOT EXISTS(SELECT FROM public.rpc_reservar_servicos_indexacao_pendentes_s2s(pg_temp.token('processar_base_conhecimento'),100) WHERE servico_id=sid);
  ASSERT NOT EXISTS(SELECT FROM public.rpc_validar_empresarios_publicados_s2s(canal,ARRAY[sid],sessao,pg_temp.token('buscar_contexto_ia')));

  SET LOCAL ROLE authenticated;
  dados := dados || '{"autoriza_publicacao":true}';
  ASSERT public.rpc_cadastro_web_salvar(dados)=salvo;
  RESET ROLE;
  ASSERT EXISTS(SELECT FROM net.http_request_queue WHERE convert_from(body,'UTF8') LIKE '%' || sid::text || '%'), 'Sem disparo automático';
  -- Simular contatos legados que não podem ir para a conversa.
  UPDATE private.empresas SET email_publico='legado@example.com', links_publicos=links_publicos ||
    '[{"tipo":"site","url":"https://privado.example"},{"tipo":"instagram","url":"https://privado.example/instagram.com"}]'::jsonb
  WHERE id=(salvo->>'empresa_id')::uuid;
  SET LOCAL ROLE service_role;
  PERFORM pg_temp.indexar(sid,'Mecânica');
  SELECT * INTO item FROM public.rpc_buscar_candidatos_servicos_s2s(canal,'Zetapublicacao',NULL,30,sessao,pg_temp.token('buscar_contexto_ia')) WHERE servico_id=sid;
  ASSERT FOUND AND item.telefone IS NULL AND item.responsavel_publico='Ana' AND item.email IS NULL
    AND jsonb_array_length(item.links_publicos)=2 AND item.links_publicos::text NOT LIKE '%privado.example%', 'Busca inicial';
  SELECT * INTO item FROM public.rpc_validar_empresarios_publicados_s2s(canal,ARRAY[sid],sessao,pg_temp.token('buscar_contexto_ia'));
  ASSERT FOUND AND item.email IS NULL AND jsonb_array_length(item.links_publicos)=2;

  SET LOCAL ROLE authenticated;
  PERFORM set_config('request.jwt.claims',outro,true);
  ASSERT public.rpc_meu_cadastro()->>'cadastrado'='false';
  ASSERT public.rpc_cadastro_web_salvar((dados - 'telefone') || salvo || '{"autoriza_publicacao":false,"empresa_nome":"Outro"}')->>'empresa_id' <> salvo->>'empresa_id';
  PERFORM set_config('request.jwt.claims',titular,true);
  ASSERT public.rpc_meu_cadastro() #>> '{empresa,nome}'='Empresa US08';
  dados := dados || '{"empresa_telefone":"47988882222"}';
  ASSERT public.rpc_cadastro_web_salvar(dados)=salvo;
  SET LOCAL ROLE service_role;
  SELECT * INTO item FROM public.rpc_validar_empresarios_publicados_s2s(canal,ARRAY[sid],sessao,pg_temp.token('buscar_contexto_ia'));
  ASSERT FOUND AND item.telefone='+5547988882222', 'Alteração de contato sem reindexação';
  SET LOCAL ROLE authenticated;
  dados := dados || '{"publicar_telefone":false,"publicar_responsavel":false,"empresa_nome":"Nova US08","servico_nome":"Zetarevisado","servico_descricao":"Funilaria"}';
  ASSERT public.rpc_cadastro_web_salvar(dados)=salvo, 'Renomear criou outra ficha';
  SET LOCAL ROLE service_role;
  PERFORM pg_temp.indexar(sid,'Funilaria');
  SELECT * INTO item FROM public.rpc_buscar_candidatos_servicos_s2s(canal,'Zetarevisado',NULL,30,sessao,pg_temp.token('buscar_contexto_ia')) WHERE servico_id=sid;
  ASSERT FOUND AND item.telefone IS NULL AND item.responsavel_publico IS NULL AND item.descricao='Funilaria';
  SET LOCAL ROLE authenticated;
  ASSERT public.rpc_cadastro_web_salvar(dados || '{"autoriza_publicacao":false}')=salvo;
  perfil := public.rpc_meu_cadastro();
  ASSERT perfil #>> '{empresa,publicado}'='false' AND perfil #>> '{empresa,email_contato}'='comercial@example.com'
    AND perfil #>> '{empresa,site}'='https://privado.example' AND perfil #>> '{empresa,telefone_contato}'='+5547988882222'
    AND perfil #>> '{empresa,responsavel_contato}'='Ana', 'Perda de dados privados';
  SET LOCAL ROLE service_role;
  ASSERT NOT EXISTS(SELECT FROM public.rpc_buscar_candidatos_servicos_s2s(canal,'Zetarevisado',NULL,30,sessao,pg_temp.token('buscar_contexto_ia')) WHERE servico_id=sid);
  ASSERT NOT EXISTS(SELECT FROM public.rpc_validar_empresarios_publicados_s2s(canal,ARRAY[sid],sessao,pg_temp.token('buscar_contexto_ia')));
  RAISE NOTICE 'US-08 OK';
END;
$$;
ROLLBACK;
