/* Ficha do funcionário (RH/admin): situação agora, presença do mês em
 * calendário, entradas e saídas, celulares e ocorrências.
 * Tudo vem de ficha_funcionario (migration 08); o documento aparece só
 * com o final, como nas outras telas. */
iniciarPagina('funcionario', async () => {
  const DIAS_CURTOS = ['Seg', 'Ter', 'Qua', 'Qui', 'Sex', 'Sáb', 'Dom'];
  const MESES = ['janeiro', 'fevereiro', 'março', 'abril', 'maio', 'junho', 'julho', 'agosto', 'setembro', 'outubro', 'novembro', 'dezembro'];
  const diaIso = iso => { const d = new Date(iso + 'T12:00:00Z').getUTCDay(); return d === 0 ? 7 : d; };
  const fmtDiaMes = iso => iso.slice(8, 10) + '/' + iso.slice(5, 7);
  const primeiroDoMes = iso => iso.slice(0, 8) + '01';
  const ultimoDoMes = iso => somarDias(primeiroDoMes(somarDias(primeiroDoMes(iso), 32)), -1);
  const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

  const params = new URLSearchParams(location.search);
  const id = params.get('id') || '';
  if (!UUID.test(id)) {
    $('#f-nome').textContent = 'Funcionário não informado';
    $('#f-dados').textContent = 'Abra a ficha pela lista de Funcionários.';
    return;
  }
  let mes = /^\d{4}-\d{2}$/.test(params.get('mes') || '') ? params.get('mes') + '-01' : primeiroDoMes(hojeIso());
  let dados = null, seq = 0;

  // ---------------- cabeçalho ----------------
  function cabecalho(f) {
    const p = f.pessoa;
    $('#f-nome').textContent = p.nome;
    $('#f-dados').textContent = juntar('Matrícula ' + p.matricula, p.setor || 'Sem setor',
      p.documento_final && (p.documento_tipo === 'cpf' ? 'CPF' : 'Doc.') + ' •••' + p.documento_final,
      'Cadastrado em ' + fmtData(p.criado_em));
    document.title = p.nome + ' · SafeAccess Sacchelli';

    const ativos = f.aparelhos.filter(a => !a.revogado_em).length;
    const b = [];
    b.push(p.ativo ? badge('ok', 'Ativo') : badge('neutro', 'Inativo'));
    b.push(f.dentro ? badge('ok', 'Dentro desde ' + fmtHora(f.dentro.entrada_em)) : badge('neutro', 'Fora da empresa'));
    if (!p.tem_login) b.push(badge('warn', 'Sem acesso ao app'));
    else if (ativos) b.push(badge('ok', ativos === 1 ? '1 celular' : `${ativos} celulares`));
    else b.push(badge('warn', p.convite_expira_em ? 'Convite pendente' : 'Sem celular'));
    $('#f-badges').replaceChildren(...b);
  }

  // ---------------- indicadores ----------------
  function indicadores(f) {
    const r = f.resumo;
    $('#k-pont').textContent = r.pontualidade == null ? '—' : fmtNum(r.pontualidade, 1) + '%';
    $('#k-pont-sub').textContent = `${fmtNum(r.no_horario)} ${r.no_horario === 1 ? 'dia' : 'dias'} no horário`;
    $('#k-atrasos').textContent = fmtNum(r.atrasado + r.fora_limite);
    $('#k-atrasos-sub').textContent = `${fmtNum(r.fora_limite)} passaram do limite · ${fmtNum(r.liberadas)} liberados`;
    $('#k-faltas').textContent = fmtNum(r.falta);
    $('#k-faltas-sub').textContent = `${fmtNum(r.ausencias)} dias de férias, folga ou afastamento`;
    $('#k-chegada').textContent = r.chegada_media || '—';
    const prevista = f.dias.find(d => d.prevista);
    $('#k-chegada-sub').textContent = prevista ? 'entrada prevista ' + prevista.prevista : '';
    $('#k-tempo').textContent = fmtDuracao(r.media_dia_min);
    $('#k-tempo-sub').textContent = `${fmtNum(r.dias_com_entrada)} ${r.dias_com_entrada === 1 ? 'dia' : 'dias'} com entrada · ${fmtDuracao(r.minutos_total)} no total`;
  }

  // ---------------- calendário ----------------
  function calendario(f) {
    const hoje = hojeIso(), cal = $('#calendario');
    const celulas = DIAS_CURTOS.map(d => el('div', 'cab', d));
    for (let i = 1; i < diaIso(f.dias[0].data); i++) celulas.push(el('div', 'dia fora'));
    for (const d of f.dias) {
      const [cor, texto] = STATUS_DIA[d.status] || ['vazio', d.status];
      const c = el('div', 'dia' + (d.data === hoje ? ' hoje' : ''));
      const bola = el('i', 'bola ' + cor + (d.liberada ? ' liberada' : ''));
      const partes = [fmtDiaMes(d.data), texto];
      if (d.chegada_em) partes.push('chegou às ' + fmtHora(d.chegada_em));
      if (d.liberada) partes.push('liberado: ' + d.motivo_liberacao);
      const rotulo = partes.join(' · ');
      bola.setAttribute('role', 'img');
      bola.setAttribute('aria-label', rotulo);
      c.title = rotulo;
      filhos(c, el('span', 'num', String(Number(d.data.slice(8, 10)))), bola,
        el('span', 'bola-hora', d.chegada_em ? fmtHora(d.chegada_em) : ''));
      celulas.push(c);
    }
    cal.replaceChildren(...celulas);
  }

  // ---------------- celulares e ocorrências ----------------
  function aparelhos(f) {
    $('#f-aparelhos').replaceChildren(...(f.aparelhos.length ? f.aparelhos.map(a => {
      const li = el('li'), t = el('div');
      filhos(t, el('strong', null, a.dispositivo || 'Celular'),
        el('div', 'muted', juntar('Cadastrado em ' + fmtData(a.cadastrado_em), a.ultimo_uso_em && 'último uso ' + fmtDataHora(a.ultimo_uso_em))));
      li.append(t, a.revogado_em ? badge('neutro', 'Revogado') : badge('ok', 'Ativo'));
      return li;
    }) : [el('li', 'muted', f.pessoa.tem_login ? 'Nenhum celular cadastrado ainda.' : 'Sem acesso ao app. Crie o acesso na tela Funcionários.')]));
  }

  function ocorrencias(f) {
    const itens = [];
    for (const d of f.dias) {
      if (d.liberada) itens.push({ quando: d.chegada_em, texto: `Entrada liberada fora do horário. Motivo: ${d.motivo_liberacao}`, tipo: ['warn', 'Liberação'] });
      else if (d.status === 'falta') itens.push({ quando: d.data + 'T12:00:00Z', texto: 'Não veio', tipo: ['bad', 'Falta'], soData: true });
    }
    for (const a of f.alertas) {
      if (a.tipo === 'fora_do_horario') itens.push({ quando: a.criado_em, texto: a.mensagem, tipo: ['bad', 'Fora do horário'] });
    }
    itens.sort((x, y) => new Date(y.quando) - new Date(x.quando));
    $('#f-ocorrencias').replaceChildren(...(itens.length ? itens.slice(0, 30).map(i => {
      const li = el('li'), t = el('div');
      filhos(t, el('div', null, i.texto), el('div', 'quando', i.soData ? fmtData(i.quando) : fmtDataHora(i.quando)));
      li.append(t, badge(...i.tipo));
      return li;
    }) : [el('li', 'muted', 'Nenhuma ocorrência no mês.')]));
  }

  // ---------------- movimentações ----------------
  const duracaoMin = m => (m.saida_em ? (new Date(m.saida_em) - new Date(m.entrada_em)) / 60000 : null);

  // "QR Code" quando entrada e saída foram iguais; senão diz cada uma
  function comoRegistrou(m) {
    if (!m.metodo_saida || m.metodo_saida === m.metodo_entrada) return METODOS[m.metodo_entrada];
    return `Entrada: ${METODOS[m.metodo_entrada]} · Saída: ${METODOS[m.metodo_saida]}`;
  }

  function movimentacoes(f) {
    const n = f.movimentacoes.length;
    $('#mov-total').textContent = n ? `${n} ${n === 1 ? 'registro' : 'registros'}` : '';
    $('#t-mov').replaceChildren(...(n ? f.movimentacoes.map(m => {
      const tr = el('tr');
      tr.append(
        td(fmtData(m.entrada_em)),
        td(fmtHora(m.entrada_em)),
        td(m.saida_em ? fmtHora(m.saida_em) + (isoBrasilia(new Date(m.saida_em)) !== isoBrasilia(new Date(m.entrada_em)) ? ' (' + fmtData(m.saida_em) + ')' : '') : badge('ok', 'Dentro')),
        td(fmtDuracao(duracaoMin(m))),
        td(comoRegistrou(m)),
        td(m.entrada_por || '—'));
      return tr;
    }) : [linhaVazia(6, 'Nenhuma entrada no mês.')]));
  }

  // ---------------- carregar o mês ----------------
  async function carregar() {
    const atual = ++seq;
    const [a, m] = mes.split('-');
    $('#mes-titulo').textContent = MESES[Number(m) - 1] + ' de ' + a;
    $('#mes-prox').disabled = mes >= primeiroDoMes(hojeIso());
    history.replaceState(null, '', `?id=${encodeURIComponent(id)}&mes=${mes.slice(0, 7)}`);
    try {
      const f = await API.fichaFuncionario(id, mes, ultimoDoMes(mes));
      if (atual !== seq) return;
      dados = f;
      $('#sem-config').hidden = f.configurado;
      cabecalho(f);
      indicadores(f);
      calendario(f);
      aparelhos(f);
      ocorrencias(f);
      movimentacoes(f);
    } catch (e) {
      if (e && e.codigo === 'P0002') {
        $('#f-nome').textContent = 'Funcionário não encontrado';
        $('#f-dados').textContent = 'Abra a ficha pela lista de Funcionários.';
        return;
      }
      tratarErro(e);
    }
  }

  $('#mes-ant').addEventListener('click', () => { mes = primeiroDoMes(somarDias(mes, -1)); carregar(); });
  $('#mes-prox').addEventListener('click', () => { mes = primeiroDoMes(somarDias(mes, 32)); carregar(); });
  $('#mes-atual').addEventListener('click', () => { mes = primeiroDoMes(hojeIso()); carregar(); });

  $('#exportar').addEventListener('click', () => {
    if (!dados) return;
    const p = dados.pessoa;
    const porDia = new Map();
    for (const m of dados.movimentacoes) {
      const k = isoBrasilia(new Date(m.entrada_em));
      if (!porDia.has(k)) porDia.set(k, []);
      porDia.get(k).push(m);
    }
    baixarCsv(`ficha_${p.matricula}_${mes.slice(0, 7)}.csv`, [
      ['Funcionário', 'Matrícula', 'Data', 'Situação', 'Chegada', 'Liberação', 'Entradas', 'Tempo na empresa'],
      ...dados.dias.map(d => {
        const movs = (porDia.get(d.data) || []).slice().reverse();
        const min = movs.reduce((s, m) => s + (duracaoMin(m) || 0), 0);
        return [p.nome, p.matricula, fmtDiaMes(d.data) + '/' + d.data.slice(0, 4), (STATUS_DIA[d.status] || [, d.status])[1],
          d.chegada_em ? fmtHora(d.chegada_em) : '', d.liberada ? d.motivo_liberacao : '',
          movs.map(m => fmtHora(m.entrada_em) + '–' + (m.saida_em ? fmtHora(m.saida_em) : 'dentro')).join(' / '),
          movs.length ? fmtDuracao(min) : ''];
      }),
    ]);
  });

  await carregar();
});
