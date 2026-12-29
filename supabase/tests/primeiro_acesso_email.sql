\set ON_ERROR_STOP on

BEGIN;

INSERT INTO auth.users (id, email, email_confirmed_at)
VALUES
  ('29e10000-0000-4000-8000-000000000001', 'elo-teste-legado@example.com', now()),
  ('29e10000-0000-4000-8000-000000000002', 'elo-teste-incompleto@example.com', now()),
  ('29e10000-0000-4000-8000-000000000003', 'elo-teste-novo@example.com', now()),
  ('29e10000-0000-4000-8000-000000000004', 'elo-teste-conflito@example.com', now()),
  ('29e10000-0000-4000-8000-000000000005', 'elo-teste-titular@example.com', now());

INSERT INTO auth.sessions (id, user_id)
SELECT id, id FROM auth.users WHERE id::text LIKE '29e10000-0000-4000-8000-00000000000%';

INSERT INTO private.cadastro (id, nome, tipo, status, email_hash, auth_user_id)
VALUES
  ('29e20000-0000-4000-8000-000000000001', 'Empresa legada', 'Pessoa', 'aprovado', private.hash_value('elo-teste-legado@example.com'), NULL),
  ('29e20000-0000-4000-8000-000000000002', 'Cadastro incompleto', 'Pessoa', 'em_andamento', private.hash_value('elo-teste-incompleto@example.com'), NULL),
  ('29e20000-0000-4000-8000-000000000004', 'Outro titular', 'Pessoa', 'aprovado', private.hash_value('elo-teste-conflito@example.com'), '29e10000-0000-4000-8000-000000000005');

INSERT INTO private.empresas (cadastro_responsavel_id, nome)
VALUES ('29e20000-0000-4000-8000-000000000001', 'Empresa de teste');

SET LOCAL ROLE anon;
DO $$
BEGIN
  IF has_function_privilege(current_user, 'public.rpc_resolver_primeiro_acesso()', 'EXECUTE') THEN
    RAISE EXCEPTION 'A RPC de primeiro acesso está disponível sem sessão';
  END IF;
END;
$$;

SET LOCAL ROLE authenticated;
DO $$
DECLARE
  v_jwt jsonb := '{"sub":"29e10000-0000-4000-8000-000000000001","session_id":"29e10000-0000-4000-8000-000000000001","email":"elo-teste-legado@example.com","amr":[{"method":"password"}]}';
BEGIN
  PERFORM set_config('request.jwt.claims', v_jwt::text, true);
  BEGIN
    PERFORM public.rpc_resolver_primeiro_acesso();
    RAISE EXCEPTION 'A RPC aceitou sessão autenticada somente por senha';
  EXCEPTION WHEN insufficient_privilege THEN
    NULL;
  END;

  BEGIN
    PERFORM public.rpc_cadastro_web_salvar('{"nome":"Teste","empresa_nome":"Teste","servico_nome":"Teste","aceita_termos":true}');
    RAISE EXCEPTION 'O formulário vinculou um cadastro sem confirmação por OTP';
  EXCEPTION WHEN SQLSTATE 'P0E01' THEN
    NULL;
  END;

  PERFORM set_config('request.jwt.claims', jsonb_set(v_jwt, '{amr,0,method}', '"otp"')::text, true);
  IF public.rpc_resolver_primeiro_acesso() IS DISTINCT FROM 'empresa_existente'
    OR public.rpc_resolver_primeiro_acesso() IS DISTINCT FROM 'empresa_existente'
    OR public.rpc_meu_cadastro() #>> '{empresa,nome}' IS DISTINCT FROM 'Empresa de teste' THEN
    RAISE EXCEPTION 'A sessão verificada não recuperou a empresa legada';
  END IF;

  PERFORM set_config('request.jwt.claims', '{"sub":"29e10000-0000-4000-8000-000000000002","session_id":"29e10000-0000-4000-8000-000000000002","email":"elo-teste-incompleto@example.com","amr":[{"method":"otp"}]}', true);
  IF public.rpc_resolver_primeiro_acesso() IS DISTINCT FROM 'cadastro_existente_sem_empresa'
    OR public.rpc_meu_cadastro() #>> '{cadastro,nome}' IS DISTINCT FROM 'Cadastro incompleto' THEN
    RAISE EXCEPTION 'O cadastro sem empresa não foi recuperado';
  END IF;

  PERFORM set_config('request.jwt.claims', '{"sub":"29e10000-0000-4000-8000-000000000004","session_id":"29e10000-0000-4000-8000-000000000004","email":"elo-teste-conflito@example.com","amr":[{"method":"otp"}]}', true);
  BEGIN
    PERFORM public.rpc_resolver_primeiro_acesso();
    RAISE EXCEPTION 'A RPC vinculou cadastro já associado a outra conta';
  EXCEPTION WHEN unique_violation THEN
    NULL;
  END;

  PERFORM set_config('request.jwt.claims', '{"sub":"29e10000-0000-4000-8000-000000000003","session_id":"29e10000-0000-4000-8000-000000000003","email":"elo-teste-novo@example.com","amr":[{"method":"otp"}]}', true);
  IF public.rpc_resolver_primeiro_acesso() IS DISTINCT FROM 'novo_cadastro'
    OR public.rpc_meu_cadastro() -> 'cadastrado' IS DISTINCT FROM 'false'::jsonb THEN
    RAISE EXCEPTION 'O primeiro acesso criou um cadastro de empresa antecipadamente';
  END IF;
END;
$$;

RESET ROLE;
DO $$
DECLARE
  v_empresa jsonb;
  v_user uuid := '29e10000-0000-4000-8000-000000000001';
  v_cadastro uuid := '29e20000-0000-4000-8000-000000000001';
BEGIN
  SELECT to_jsonb(e) INTO STRICT v_empresa FROM private.empresas e WHERE cadastro_responsavel_id = v_cadastro;
  UPDATE auth.users SET email_change = 'elo-novo@example.com' WHERE id = v_user;
  IF NOT EXISTS (SELECT 1 FROM private.cadastro WHERE id = v_cadastro AND email_hash = private.hash_value('elo-teste-legado@example.com')) THEN
    RAISE EXCEPTION 'Alteração pendente mudou o e-mail de acesso';
  END IF;
  UPDATE auth.users SET email = email_change, email_change = '' WHERE id = v_user;
  IF NOT EXISTS (SELECT 1 FROM private.cadastro WHERE id = v_cadastro AND auth_user_id = v_user
      AND email_hash = private.hash_value('elo-novo@example.com')
      AND private.decrypt_value(email_enc) = 'elo-novo@example.com')
    OR NOT EXISTS (SELECT 1 FROM private.empresas e WHERE to_jsonb(e) = v_empresa) THEN
    RAISE EXCEPTION 'A troca alterou o vínculo, o contato comercial ou não atualizou a identidade privada';
  END IF;
END;
$$;

ROLLBACK;
