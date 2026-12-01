/* Login dos operadores (porteiro, RH, admin) e do terminal pelo Supabase Auth. */
(async () => {
  if (!API.configurado) { telaSemConfiguracao(); return; }
  $('#marca').replaceWith(marca());

  const params = new URLSearchParams(location.search);
  const pedida = params.get('volta');
  // Volta para a tela pedida, se o perfil puder abri-la; senão, a tela inicial do perfil
  const destino = op => {
    const cfg = Object.hasOwn(PAGINAS, pedida || '') ? PAGINAS[pedida] : null;
    return cfg && (!cfg.perfis || cfg.perfis.includes(op.perfil)) ? cfg.href : paginaInicial(op.perfil);
  };
  const msg = $('#msg');
  if (params.get('msg')) { msg.textContent = params.get('msg'); msg.className = 'msg muted'; }

  // Já está logado? Vai direto para o sistema.
  try {
    const op = await API.sessao() && await API.operadorAtual();
    if (op) { location.replace(destino(op)); return; }
  } catch { /* segue para o login */ }

  const form = $('#form'), botao = $('#entrar');
  $('#email').focus();

  form.addEventListener('submit', async e => {
    e.preventDefault();
    const { email, senha } = Object.fromEntries(new FormData(form));
    if (!email.trim() || !senha) { msg.textContent = 'Informe e-mail e senha.'; return; }
    botao.disabled = true;
    botao.textContent = 'Entrando…';
    msg.textContent = '';
    msg.className = 'msg';
    try {
      const op = await API.entrar(email, senha);
      location.replace(destino(op));
    } catch (err) {
      msg.textContent = err.message;
      form.senha.value = '';
      form.senha.focus();
      botao.disabled = false;
      botao.textContent = 'Entrar';
    }
  });
})();
