/* Painel (RH/admin): indicadores de acesso e presença do período.
 * Os números vêm prontos do banco (painel_gerencial, migration 08), com a
 * hora do servidor em Brasília; aqui só desenhamos. */
iniciarPagina('painel', async () => {
  const DIAS_CURTOS = ['Dom', 'Seg', 'Ter', 'Qua', 'Qui', 'Sex', 'Sáb'];
  const diaSemana = iso => DIAS_CURTOS[new Date(iso + 'T12:00:00Z').getUTCDay()];
  const fmtDiaMes = iso => iso.slice(8, 10) + '/' + iso.slice(5, 7);
  const primeiroDoMes = iso => iso.slice(0, 8) + '01';
  const pct = v => (v == null ? '—' : fmtNum(v, 1) + '%');

  let dados = null, seq = 0;

  function periodoPreset(nome) {
    const hoje = hojeIso();
    switch (nome) {
      case 'hoje': return [hoje, hoje];
      case '7': return [somarDias(hoje, -6), hoje];
      case '30': return [somarDias(hoje, -29), hoje];
      case 'mes': return [primeiroDoMes(hoje), hoje];
      case 'mes-ant': { const fim = somarDias(primeiroDoMes(hoje), -1); return [primeiroDoMes(fim), fim]; }
      default: return null;
    }
  }

  function marcarPreset(nome) {
    for (const b of document.querySelectorAll('[data-periodo]')) b.setAttribute('aria-pressed', String(b.dataset.periodo === nome));
  }

  // ---------------- gráficos ----------------
  // Colunas empilhadas: uma por dia, uma cor por situação
  const SEGMENTOS = [['no_horario', 'cor-verde', 'No horário'], ['atrasado', 'cor-laranja', 'Atrasado'],
    ['fora_limite', 'cor-vermelho', 'Passou do limite'], ['falta', 'cor-falta', 'Não veio']];

  function graficoDias(porDia) {
    const total = d => SEGMENTOS.reduce((s, [k]) => s + d[k], 0);
    const max = Math.max(1, ...porDia.map(total));
    const poucos = porDia.length <= 16;
    $('#g-dia').replaceChildren(...porDia.map(d => {
      const col = el('div', 'col' + (d.expediente ? '' : ' sem-expediente'));
      const partes = [diaSemana(d.data) + ' ' + fmtDiaMes(d.data)];
      if (!d.expediente) partes.push('sem expediente');
      for (const [k, cor, texto] of SEGMENTOS) {
        if (!d[k]) continue;
        const s = el('i', 'seg ' + cor);
        s.style.height = (100 * d[k] / max) + '%';
        col.append(s);
        partes.push(`${texto}: ${d[k]}`);
      }
      partes.push(`Visitantes e terceiros: ${d.entradas_externos}`);
      col.title = partes.join(' · ');
      return col;
    }));
    $('#g-dia').setAttribute('aria-label', 'Chegadas por dia: ' + porDia.map(d =>
      fmtDiaMes(d.data) + ' ' + SEGMENTOS.map(([k, , t]) => `${t.toLowerCase()} ${d[k]}`).join(', ')).join('; '));
    // rótulos do eixo: todos os dias, ou um a cada 7 nos períodos longos
    $('#g-dia-eixo').replaceChildren(...porDia.map((d, i) => el('span', null,
      poucos ? (porDia.length <= 7 ? diaSemana(d.data) + ' ' : '') + fmtDiaMes(d.data) : (i % 7 === 0 ? fmtDiaMes(d.data) : ''))));
    const soma = porDia.reduce((s, d) => s + total(d), 0);
    $('#g-dia-total').textContent = soma ? `${fmtNum(soma)} dias de trabalho no período` : '';
  }

  function graficoHoras(porHora) {
    const max = Math.max(1, ...porHora.map(h => h.entradas));
    $('#g-hora').replaceChildren(...porHora.map(h => {
      const col = el('div', 'col');
      if (h.entradas) {
        const s = el('i', 'seg cor-azul');
        s.style.height = (100 * h.entradas / max) + '%';
        col.append(s);
      }
      col.title = `${String(h.hora).padStart(2, '0')}h: ${h.entradas} ${h.entradas === 1 ? 'entrada' : 'entradas'}`;
      return col;
    }));
    $('#g-hora').setAttribute('aria-label', 'Entradas por hora: ' + porHora.filter(h => h.entradas)
      .map(h => `${h.hora}h ${h.entradas}`).join(', '));
    $('#g-hora-eixo').replaceChildren(...porHora.map(h => el('span', null, h.hora % 3 === 0 ? String(h.hora).padStart(2, '0') + 'h' : '')));
  }

  // Barras horizontais com o número ao lado
  function barras(alvo, itens, vazio) {
    const max = Math.max(1, ...itens.map(i => i.valor));
    alvo.replaceChildren(...(itens.length ? itens.map(i => {
      const li = el('li'), trilho = el('div', 'trilho'), b = el('i', 'cor-azul');
      b.style.width = (100 * i.valor / max) + '%';
      trilho.append(b);
      li.append(el('span', 'rotulo', i.rotulo), trilho, el('strong', null, fmtNum(i.valor)));
      return li;
    }) : [el('li', 'muted', vazio)]));
  }

  function tabelas(d) {
    $('#t-ranking').replaceChildren(...(d.ranking.length ? d.ranking.map(r => {
      const quem = el('div'), a = el('a', 'link-ficha', r.nome);
      a.href = 'funcionario.html?id=' + encodeURIComponent(r.pessoa_id);
      const forte = el('strong');
      forte.append(a);
      filhos(quem, forte, el('div', 'muted', juntar(r.matricula && 'Mat. ' + r.matricula, r.setor)));
      const tr = el('tr');
      tr.append(td(quem), td(fmtNum(r.atrasado)), td(fmtNum(r.fora_limite)), td(fmtNum(r.falta)));
      return tr;
    }) : [linhaVazia(4, 'Nenhum atraso ou falta no período.')]));

    $('#t-setor').replaceChildren(...(d.por_setor.length ? d.por_setor.map(s => {
      const medidor = el('div', 'medidor'), barra = el('i');
      barra.style.width = (s.pontualidade || 0) + '%';
      medidor.append(barra);
      medidor.setAttribute('aria-hidden', 'true');
      const tr = el('tr');
      tr.append(td(s.setor), td(fmtNum(s.funcionarios)), td(el('span', 'pct', pct(s.pontualidade)), medidor));
      return tr;
    }) : [linhaVazia(3, 'Nenhum funcionário ativo.')]));
  }

  function indicadores(d) {
    const t = d.totais, p = d.presenca;
    $('#k-entradas').textContent = fmtNum(t.entradas);
    $('#k-entradas-sub').textContent = `${fmtNum(t.entradas_funcionarios)} de funcionários · ${fmtNum(t.entradas_externos)} de visitantes e terceiros`;
    $('#k-pessoas').textContent = fmtNum(t.pessoas_distintas);
    $('#k-pessoas-sub').textContent = `${fmtNum(t.externos_distintos)} visitantes e terceiros · ${fmtNum(t.dentro_agora)} dentro agora`;
    $('#k-pont').textContent = pct(p.pontualidade);
    $('#k-atrasos').textContent = fmtNum(p.atrasado + p.fora_limite);
    $('#k-atrasos-sub').textContent = `${fmtNum(p.fora_limite)} passaram do limite · ${fmtNum(p.liberadas)} liberados com motivo`;
    $('#k-faltas').textContent = fmtNum(p.falta);
    $('#k-faltas-sub').textContent = `${fmtNum(p.ausencias)} dias de férias, folga ou afastamento`;
    $('#k-perm').textContent = fmtDuracao(t.permanencia_media_min);
    $('#k-perm-sub').textContent = `${fmtNum(t.alertas)} ${t.alertas === 1 ? 'alerta' : 'alertas'} ao RH no período`;
  }

  async function carregar(de, ate) {
    const atual = ++seq;
    $('#p-de').value = de;
    $('#p-ate').value = ate;
    try {
      const d = await API.painel(de, ate);
      if (atual !== seq) return;
      dados = d;
      $('#sem-config').hidden = d.configurado;
      indicadores(d);
      graficoDias(d.por_dia);
      graficoHoras(d.por_hora);
      barras($('#g-tipo'), d.por_tipo.map(x => ({ rotulo: TIPOS_PESSOA[x.tipo] || x.tipo, valor: x.entradas })), 'Nenhuma entrada no período.');
      barras($('#g-setor-visita'), d.visitas_por_setor.map(x => ({ rotulo: x.setor, valor: x.entradas })), 'Nenhuma visita no período.');
      tabelas(d);
    } catch (e) { tratarErro(e); }
  }

  for (const b of document.querySelectorAll('[data-periodo]')) {
    b.addEventListener('click', () => {
      marcarPreset(b.dataset.periodo);
      carregar(...periodoPreset(b.dataset.periodo));
    });
  }

  $('#form-periodo').addEventListener('submit', e => {
    e.preventDefault();
    const de = $('#p-de').value, ate = $('#p-ate').value;
    if (!de || !ate) { avisar('Informe as duas datas do período.'); return; }
    if (ate < de) { avisar('A data final deve ser igual ou depois da inicial.'); return; }
    marcarPreset(null);
    carregar(de, ate);
  });

  $('#exportar').addEventListener('click', () => {
    if (!dados) return;
    const { inicio, fim } = dados.periodo;
    baixarCsv(`painel_${inicio}_a_${fim}.csv`, [
      ['Data', 'Dia', 'Expediente', 'No horário', 'Atrasado', 'Passou do limite', 'Não veio', 'Entradas de funcionários', 'Entradas de visitantes e terceiros'],
      ...dados.por_dia.map(d => [fmtDiaMes(d.data) + '/' + d.data.slice(0, 4), diaSemana(d.data), d.expediente ? 'Sim' : 'Não',
        d.no_horario, d.atrasado, d.fora_limite, d.falta, d.entradas_funcionarios, d.entradas_externos]),
    ]);
  });

  marcarPreset('mes');
  await carregar(...periodoPreset('mes'));
});
