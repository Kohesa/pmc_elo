const test = require('node:test');
const assert = require('node:assert/strict');
const path = require('node:path');
const pesquisa = require(path.join(__dirname, '../workflows/Operações Supabase - Fluxo auxiliares/Pesquisar empresários.json'));
const conversa = require(path.join(__dirname, '../workflows/Elo/Conversa com IA.json'));
const consulta = require(path.join(__dirname, '../workflows/Operações Supabase - Fluxo auxiliares/Consultar base de conhecimento.json'));

function executar(fluxo, nome, entrada, anteriores = {}) {
  const no = fluxo.nodes.find(n => n.name === nome);
  const dados = json => ({ first: () => ({ json }) });
  return new Function('$input', '$', no.parameters.jsCode)(dados(entrada), nome => dados(anteriores[nome] || {})).map(i => i.json);
}

const refs = Array.from({ length: 12 }, (_, i) => ({
  empresa_id: 'e' + i, servico_id: 's' + i, empresa: 'Antiga ' + i, servico: 'Antigo', ordem: i + 1, score: 1
}));
const atuais = refs.map((ref, i) => ({
  ...ref, empresa: 'Atual ' + i, servico: 'Revisado', email: 'oculto@example.com',
  links_publicos: [{ tipo: 'site', url: 'https://oculto.example/instagram.com' },
    { tipo: 'instagram', url: 'https://instagram.com/atual' }]
}));
const preparacao = { resolucao: {}, entidades: {}, pergunta: 'me mostra ela' };
test('triagem mantém referências e perguntas de esclarecimento sem reenviar cartões anteriores', () => {
  const preparar = (estado, anterior) => executar(consulta, 'Montar payload resolucao de busca', {
    ultima_resposta: anterior, entidades_ativas: { busca_empresarios: estado }
  }, { 'When Executed by Another Workflow': {
    pergunta: 'e a próxima?', wa_user_id: 'pessoa',
    historico_recente: [{ remetente_wa_user_id: 'bot', mensagem: anterior }]
  } })[0].body_resolucao_busca.messages.at(-1).content;
  const consultaAnterior = preparar({ resultados: refs, exibidos: 5 }, 'Telefone antigo 123456789');
  assert.doesNotMatch(consultaAnterior, /123456789/);
  assert.equal(JSON.parse(consultaAnterior).contexto_ativo.busca_empresarios.restantes, 7);
  assert.match(preparar({ pendente: true }, 'Que tipo de reparo?'), /Que tipo de reparo/);
});
function continuar(ids, detalhe) {
  const estado_busca = { resultados: refs, total: 12, exibidos: 5, empresa_ativa_id: 'e0', detalhe_servico_ids: detalhe };
  return executar(pesquisa, 'Formatar resultados restantes', { data: JSON.stringify(ids.map(i => atuais[i])) },
    { 'Preparar pesquisa': { ...preparacao, estado_busca, acao: detalhe ? 'detalhar' : 'mostrar_mais' } });
}

test('revalida a lista inteira antes de paginar e substitui uma indicação retirada', () => {
  const expr = pesquisa.nodes.find(n => n.name === 'Validar resultados restantes').parameters.jsonBody;
  const payload = new Function('$', 'return (' + expr.slice(3, -2) + ')')(() => ({
    first: () => ({ json: { estado_busca: { resultados: refs, exibidos: 5 } } })
  }));
  assert.deepEqual(payload.p_servico_ids, refs.map(r => r.servico_id));
  const pagina = continuar([11,10,9,8,7,6,4,3,2,1]);
  assert.deepEqual(pagina.map(r => r.servico_id), ['s6','s7','s8','s9','s10']);
  assert.equal(pagina[0].total_restantes_empresarios, 1);
  const estado = pagina[0].entidades_ativas.busca_empresarios;
  assert.equal(estado.exibidos, 9);
  assert.equal(estado.total, 10);
  assert.equal(estado.empresa_ativa_id, null);
  assert.doesNotMatch(JSON.stringify(pagina), /oculto|Antig/);
});
test('detalhe usa os dados atuais e não substitui uma empresa retirada por outra', () => {
  const [item] = continuar([0,1], ['s1']);
  assert.match(item.conteudo, /Atual 1/);
  assert.doesNotMatch(item.conteudo, /Antig|oculto/);
  const [removida] = continuar([0], ['s1']);
  assert.equal(removida.conteudo, null);
  assert.match(removida.pergunta_clarificacao, /não está mais disponível/);
  const [vazio] = continuar([]);
  assert.deepEqual(vazio.entidades_ativas.busca_empresarios.resultados, []);
  assert.equal(vazio.total_restantes_empresarios, 0);
});
test('busca, prompt e cartão usam apenas os contatos autorizados desta consulta', () => {
  const [item] = executar(pesquisa, 'Formatar pesquisa de empresários', {}, {
    'Preparar pesquisa': preparacao, 'Aplicar reranking': { candidatos: [atuais[1]] }
  });
  assert.doesNotMatch(JSON.stringify(item), /oculto/);
  const contexto_busca = { dominio_busca: 'empresarios', tipo_intencao: 'detalhe_empresa',
    documentos: [{ documento_id: 's1', chunks: [item] }] };
  const [pedido] = executar(conversa, 'Refinar json ia', {
    contexto_busca, conhecimentos: [item], conversa: [{ mensagem: 'Antiga 1, telefone 123456789', remetente_wa_user_id: 'bot' }]
  }, { 'When Executed by Another Workflow': { wa_user_id: 'visitante', mensagem: 'qual o contato?' } });
  assert.doesNotMatch(JSON.stringify(pedido.body.messages), /123456789|oculto|Antiga 1/);
  assert.match(JSON.stringify(pedido.body.messages), /instagram.com/);
  contexto_busca.tipo_intencao = 'busca_servico';
  const [resposta] = executar(conversa, 'Padronizar apresentacao empresarios', {}, {
    'Compilar chunks relevantes': { contexto_busca }
  });
  assert.match(resposta.p_ultima_resposta, /instagram.com/);
  assert.doesNotMatch(resposta.p_ultima_resposta, /oculto|E-mail|Site:|WhatsApp/);
});
