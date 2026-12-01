/* Presença (RH/admin): bolinhas da semana, alertas, horário de entrada,
 * feriados e ausências. As cores são calculadas no banco (espelho_semana),
 * com a hora do servidor: o relógio deste computador não influencia. */
iniciarPagina('presenca', async () => {
  const DIAS_CURTOS = ['', 'Seg', 'Ter', 'Qua', 'Qui', 'Sex', 'Sáb', 'Dom'];

  // status do banco → cor da bolinha e texto
  const STATUS = {
    no_horario:    ['verde',    'No horário'],
    atrasado:      ['laranja',  'Atrasado (dentro do limite)'],
    fora_limite:   ['vermelho', 'Passou do horário limite'],
    falta:         ['vermelho', 'Não veio'],
    aguardando:    ['vazio',    'Ainda não chegou'],
    futuro:        ['vazio',    'Dia futuro'],
    sem_cadastro:  ['vazio',    'Antes do cadastro'],
    sem_jornada:   ['vazio',    'Horário não configurado'],
    fim_de_semana: ['cinza',    'Sem expediente'],
    feriado:       ['cinza',    'Feriado'],
    ferias:        ['cinza',    'Férias'],
    folga:         ['cinza',    'Folga'],
    afastamento:   ['cinza',    'Afastamento'],
    outro:         ['cinza',    'Ausência'],
  };
  const TIPOS_AUSENCIA = { ferias: 'Férias', folga: 'Folga', afastamento: 'Afastamento', outro: 'Outro' };

  // ISO: 1 = segunda ... 7 = domingo
  const diaIso = iso => { const d = new Date(iso + 'T12:00:00Z').getUTCDay(); return d === 0 ? 7 : d; };
  const segunda = iso => somarDias(iso, 1 - diaIso(iso));
  const fmtDiaMes = iso => iso.slice(8, 10) + '/' + iso.slice(5, 7);

  let cfg = await API.configPresenca();
  let inicio = segunda(hojeIso());
  let seq = 0;

  // ---------------- Bolinhas da semana ----------------
  function diasDaSemana() {
    return [...cfg.dias_semana].sort((a, b) => a - b).map(d => somarDias(inicio, d - 1));
  }

  function bolinha(dia) {
    const [cor, texto] = STATUS[dia.status] || ['vazio', dia.status];
    const b = el('i', 'bola ' + cor + (dia.liberada ? ' liberada' : ''));
    const partes = [DIAS_CURTOS[diaIso(dia.data)] + ' ' + fmtDiaMes(dia.data), texto];
    if (dia.chegada_em) partes.push('chegou às ' + fmtHora(dia.chegada_em) + (dia.prevista ? ' (entrada ' + dia.prevista + ')' : ''));
    if (dia.liberada) partes.push('liberado: ' + dia.motivo_liberacao);
    const rotulo = partes.join(' · ');
    b.title = rotulo;
    b.setAttribute('role', 'img');
    b.setAttribute('aria-label', rotulo);
    return b;
  }

  async function carregarSemana() {
    const atual = ++seq;
    const dias = diasDaSemana(), hoje = hojeIso();
    $('#sem-titulo').textContent = 'Semana de ' + fmtDiaMes(dias[0]) + ' a ' + fmtDiaMes(dias[dias.length - 1]);
    $('#sem-config').hidden = Boolean(cfg.hora_entrada);

    const cab = $('#sem-cab');
    cab.replaceChildren(el('th', null, 'Funcionário'), ...dias.map(d => {
      const th = el('th', 'dia' + (d === hoje ? ' hoje' : ''));
      filhos(th, el('div', null, DIAS_CURTOS[diaIso(d)]), el('small', null, fmtDiaMes(d)));
      return th;
    }));

    try {
      const linhas = await API.espelhoSemana(inicio, $('#f-setor').value, $('#f-busca').value.trim());
      if (atual !== seq) return;
      if (!linhas.length) { $('#sem-corpo').replaceChildren(linhaVazia(dias.length + 1, 'Nenhum funcionário ativo encontrado.')); return; }
      $('#sem-corpo').replaceChildren(...linhas.map(f => {
        const quem = el('div');
        filhos(quem, el('strong', null, f.nome), el('div', 'muted', juntar(f.matricula && 'Mat. ' + f.matricula, f.setor)));
        const tr = el('tr');
        tr.append(td(quem), ...f.dias.map(d => {
          const c = td(bolinha(d), el('span', 'bola-hora', d.chegada_em ? fmtHora(d.chegada_em) : ''));
          c.className = 'dia' + (d.data === hoje ? ' hoje' : '');
          return c;
        }));
        return tr;
      }));
    } catch (e) { tratarErro(e); }
  }

  $('#sem-ant').addEventListener('click', () => { inicio = somarDias(inicio, -7); carregarSemana(); });
  $('#sem-prox').addEventListener('click', () => { inicio = somarDias(inicio, 7); carregarSemana(); });
  $('#sem-hoje').addEventListener('click', () => { inicio = segunda(hojeIso()); carregarSemana(); });
  $('#f-setor').addEventListener('change', carregarSemana);
  $('#f-busca').addEventListener('input', debounce(carregarSemana, 350));

  // ---------------- Alertas ----------------
  let alertas = [];
  async function carregarAlertas() {
    alertas = await API.alertas(true);
    $('#al-total').textContent = alertas.length;
    $('#al-lidos').disabled = !alertas.length;
    $('#al-lista').replaceChildren(...(alertas.length ? alertas.map(a => {
      const li = el('li'), t = el('div');
      filhos(t, el('div', null, a.mensagem), el('div', 'quando', fmtDataHora(a.criado_em)));
      li.append(t, badge(a.tipo === 'liberacao_manual' ? 'warn' : 'bad', a.tipo === 'liberacao_manual' ? 'Liberação' : 'Fora do horário'));
      return li;
    }) : [el('li', 'muted', 'Nenhum alerta pendente.')]));
  }
  $('#al-lidos').addEventListener('click', async () => {
    const b = $('#al-lidos');
    b.disabled = true;
    try {
      await API.marcarAlertasLidos(alertas.map(a => a.id));
      await carregarAlertas();
    } catch (e) { tratarErro(e); b.disabled = false; }
  });
  API.aoNovoAlerta(a => {
    avisar(a.mensagem, 'alerta');
    carregarAlertas().catch(tratarErro);
    carregarSemana();
  });

  // ---------------- Horário de entrada ----------------
  function preencherConfig() {
    $('#cfg-hora').value = cfg.hora_entrada ? cfg.hora_entrada.slice(0, 5) : '';
    $('#cfg-tol').value = cfg.tolerancia_min;
    $('#cfg-lim').value = cfg.limite_min;
    $('#cfg-bloq').checked = cfg.bloquear_fora_limite;
    $('#cfg-dias').replaceChildren(...[1, 2, 3, 4, 5, 6, 7].map(d => {
      const l = el('label'), c = el('input');
      c.type = 'checkbox'; c.value = d; c.checked = cfg.dias_semana.includes(d);
      l.append(c, document.createTextNode(DIAS_CURTOS[d]));
      return l;
    }));
  }

  $('#form-cfg').addEventListener('submit', async e => {
    e.preventDefault();
    const msg = $('#cfg-msg');
    msg.className = 'msg';
    const tol = Number($('#cfg-tol').value), lim = Number($('#cfg-lim').value);
    const dias = [...$('#cfg-dias').querySelectorAll('input:checked')].map(c => Number(c.value));
    if (!$('#cfg-hora').value) { msg.textContent = 'Informe o horário de entrada.'; $('#cfg-hora').focus(); return; }
    if (!Number.isInteger(tol) || tol < 0 || tol > 60) { msg.textContent = 'Tolerância entre 0 e 60 minutos.'; return; }
    if (!Number.isInteger(lim) || lim < tol || lim > 240) { msg.textContent = 'O limite deve ser maior ou igual à tolerância (até 240 minutos).'; return; }
    if (!dias.length) { msg.textContent = 'Marque pelo menos um dia de trabalho.'; return; }
    $('#cfg-salvar').disabled = true;
    try {
      await API.salvarConfigPresenca(cfg.id, {
        hora_entrada: $('#cfg-hora').value, tolerancia_min: tol, limite_min: lim,
        bloquear_fora_limite: $('#cfg-bloq').checked, dias_semana: dias,
      });
      cfg = await API.configPresenca();
      preencherConfig();
      msg.textContent = 'Horário salvo. Vale a partir da próxima chegada.';
      msg.className = 'msg ok';
      await carregarSemana();
    } catch (err) {
      msg.textContent = err.message;
      if (err.codigo === 'sessao') tratarErro(err);
    } finally { $('#cfg-salvar').disabled = false; }
  });

  // ---------------- Feriados ----------------
  async function carregarFeriados() {
    const lista = await API.feriados(somarDias(hojeIso(), -60));
    $('#fer-lista').replaceChildren(...(lista.length ? lista.map(f => {
      const li = el('li'), t = el('div');
      filhos(t, el('strong', null, fmtDiaMes(f.data) + '/' + f.data.slice(0, 4)), el('div', 'muted', f.descricao));
      li.append(t, botaoConfirmar('Excluir', 'Confirmar?', async () => {
        await API.excluirFeriado(f.id);
        avisar('Feriado excluído.', 'ok');
        await Promise.all([carregarFeriados(), carregarSemana()]);
      }));
      return li;
    }) : [el('li', 'muted', 'Nenhum feriado cadastrado.')]));
  }

  $('#form-fer').addEventListener('submit', async e => {
    e.preventDefault();
    const data = $('#fer-data').value, desc = $('#fer-desc').value.trim();
    if (!data || desc.length < 2) { avisar('Informe a data e a descrição do feriado.'); return; }
    try {
      await API.criarFeriado(data, desc);
      $('#form-fer').reset();
      avisar('Feriado adicionado.', 'ok');
      await Promise.all([carregarFeriados(), carregarSemana()]);
    } catch (err) {
      avisar(err.message);
    }
  });

  // ---------------- Ausências ----------------
  async function carregarAusencias() {
    const lista = await API.ausencias(hojeIso());
    $('#aus-lista').replaceChildren(...(lista.length ? lista.map(a => {
      const li = el('li'), t = el('div');
      const periodo = a.inicio === a.fim ? fmtData(a.inicio + 'T12:00:00Z') : `${fmtData(a.inicio + 'T12:00:00Z')} a ${fmtData(a.fim + 'T12:00:00Z')}`;
      filhos(t, el('strong', null, a.pessoas ? a.pessoas.nome : '—'), el('div', 'muted', juntar(TIPOS_AUSENCIA[a.tipo], periodo)));
      li.append(t, botaoConfirmar('Excluir', 'Confirmar?', async () => {
        await API.excluirAusencia(a.id);
        avisar('Ausência excluída.', 'ok');
        await Promise.all([carregarAusencias(), carregarSemana()]);
      }));
      return li;
    }) : [el('li', 'muted', 'Nenhuma ausência atual ou futura.')]));
  }

  $('#form-aus').addEventListener('submit', async e => {
    e.preventDefault();
    const msg = $('#aus-msg');
    msg.className = 'msg full sem-margem';
    const a = { pessoaId: $('#aus-pessoa').value, tipo: $('#aus-tipo').value, inicio: $('#aus-inicio').value, fim: $('#aus-fim').value };
    if (!a.pessoaId) { msg.textContent = 'Selecione o funcionário.'; return; }
    if (!a.inicio || !a.fim) { msg.textContent = 'Informe o período.'; return; }
    if (a.fim < a.inicio) { msg.textContent = 'A data final é antes da inicial.'; return; }
    try {
      await API.criarAusencia(a);
      $('#form-aus').reset();
      msg.textContent = 'Ausência lançada.';
      msg.className = 'msg full sem-margem ok';
      await Promise.all([carregarAusencias(), carregarSemana()]);
    } catch (err) {
      msg.textContent = err.message;
    }
  });

  // ---------------- Início ----------------
  const [setores, funcionarios] = await Promise.all([API.setores(), API.funcionarios()]);
  for (const s of setores) $('#f-setor').append(new Option(s.nome, s.id));
  for (const f of funcionarios.filter(x => x.ativo)) {
    $('#aus-pessoa').append(new Option(juntar(f.nome, f.matricula && 'mat. ' + f.matricula), f.pessoa_id));
  }
  preencherConfig();
  await Promise.all([carregarSemana(), carregarAlertas(), carregarFeriados(), carregarAusencias()]);
  setInterval(() => { if (!document.hidden) carregarSemana(); }, 60000);
});
