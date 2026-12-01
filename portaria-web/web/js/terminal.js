/* Terminal de acesso: computador que só lê o QR Code dos funcionários.
 * O login do perfil "terminal" não vê pessoas, histórico nem relatórios:
 * pelo banco, ele só consegue chamar consumir_qr_token() e agora_servidor(). */
iniciarPagina('terminal', async () => {
  const st = $('#cam-status'), res = $('#resultado'), espera = $('#espera');
  let resTimer;

  // ---------------- Relógio com a hora do servidor ----------------
  function tique() {
    const agora = Relogio.agora();
    $('#hora').textContent = fmtHoraSeg(agora);
    $('#data').textContent = agora.toLocaleDateString('pt-BR', { weekday: 'long', day: '2-digit', month: 'long', timeZone: FUSO });
  }
  tique();
  setInterval(tique, 1000);

  // ---------------- Resultado em destaque ----------------
  function mostrar({ ok, titulo, nome, detalhe }) {
    res.className = 'resultado ' + (ok ? 'ok' : 'bad');
    filhos(res, el('strong', 'res-titulo', titulo), nome && el('div', 'res-nome', nome), detalhe && el('div', 'muted', detalhe));
    res.hidden = false;
    espera.hidden = true;
    clearTimeout(resTimer);
    resTimer = setTimeout(() => { res.hidden = true; espera.hidden = false; }, 8000);
  }

  // ---------------- Leitura do QR ----------------
  const FORMATO_TOKEN = /^[0-9a-f]{64}$/i;
  const jaLidos = new Set();

  async function aoLerQr(valor) {
    if (jaLidos.has(valor)) return;
    jaLidos.add(valor);
    if (jaLidos.size > 200) jaLidos.delete(jaLidos.values().next().value);

    if (!FORMATO_TOKEN.test(valor)) {
      mostrar({ ok: false, titulo: 'QR CODE NÃO RECONHECIDO', detalhe: 'Use o QR Code do app SafeAccess.' });
      await pausa(1500);
      return;
    }
    st.textContent = 'Validando…';
    try {
      const r = await API.consumirQr(valor);
      const p = r.pessoa || {};
      if (r.status === 'autorizado') {
        mostrar({
          ok: true,
          titulo: r.tipo === 'saida' ? 'SAÍDA REGISTRADA' : 'ENTRADA AUTORIZADA',
          nome: p.nome,
          detalhe: juntar(fmtHora(Relogio.agora()), r.tipo === 'entrada' && r.presenca === 'atrasado' && 'Chegada com atraso registrada'),
        });
      } else if (r.status === 'fora_do_horario') {
        mostrar({ ok: false, titulo: 'ENTRADA NÃO AUTORIZADA', nome: p.nome,
          detalhe: 'Fora do horário limite. Procure a portaria. O RH já foi avisado.' });
      } else {
        mostrar({ ok: false, titulo: 'ACESSO NEGADO', detalhe: r.mensagem || 'QR Code inválido.' });
      }
    } catch (e) {
      mostrar({ ok: false, titulo: 'FALHA NA VALIDAÇÃO', detalhe: e.message });
      jaLidos.delete(valor);
      if (e.codigo === 'sessao') tratarErro(e);
    } finally {
      st.textContent = 'Leitor ativo.';
    }
    await pausa(2500);
  }

  const leitor = criarLeitorQr($('#video'), aoLerQr);

  async function ligarCamera() {
    $('#cam-btn').hidden = true;
    st.textContent = 'Solicitando acesso à câmera…';
    try {
      await leitor.iniciar();
      $('#placeholder').hidden = true;
      $('#live').hidden = false;
      st.textContent = 'Leitor ativo.';
    } catch (e) {
      const motivos = {
        NotAllowedError: 'Acesso à câmera bloqueado. Libere a câmera para este site e clique em “Ativar câmera”.',
        NotFoundError: 'Nenhuma câmera encontrada. Procure a portaria.',
        NotReadableError: 'A câmera está em uso por outro programa. Feche-o e clique em “Ativar câmera”.',
        InsecureContext: 'A câmera só funciona com HTTPS (ou em localhost).',
      };
      st.textContent = motivos[e.name] || 'Não foi possível ligar a câmera.';
      $('#cam-btn').hidden = false;
      console.warn(e);
    }
  }
  $('#cam-btn').addEventListener('click', ligarCamera);
  window.addEventListener('pagehide', () => leitor.parar());
  ligarCamera();
});
