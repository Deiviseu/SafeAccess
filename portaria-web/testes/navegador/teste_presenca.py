"""Teste no Chrome (headless) das telas da migration 07: terminal, liberação
fora do horário, documento conferido, tela Presença (bolinhas, alertas,
horário, feriados, ausências) e hora do servidor.

O computador do teste finge estar com o relógio 3 h ADIANTADO e no fuso de
Tóquio: as telas precisam mostrar a hora do servidor, em Brasília.

Pré-requisitos: banco recém-criado (00_stub → migrations → 10_seed),
servidor-teste.mjs rodando, Chrome em /usr/bin/google-chrome."""
import json, os, re, subprocess, urllib.request
from datetime import datetime, timedelta, timezone
from playwright.sync_api import sync_playwright, expect

BASE = 'http://127.0.0.1:8787'
SHOTS = '/tmp/shots'
os.makedirs(SHOTS, exist_ok=True)
SENHA = 'senha-teste-123'
AQUI = os.path.dirname(os.path.abspath(__file__))
erros = []
expect.set_options(timeout=15000)

# Relógio do "computador da portaria" 3 h adiantado (Date e Date.now)
RELOGIO_ERRADO = """(() => {
  const OFF = 3 * 3600 * 1000, D = Date;
  class F extends D { constructor(...a) { a.length ? super(...a) : super(D.now() + OFF); } static now() { return D.now() + OFF; } }
  window.Date = F;
})();"""


def sql(q):
    r = subprocess.run(['psql', '-h', '/tmp', '-p', '5433', '-U', 'postgres', '-d', 'safeaccess', '-v', 'ON_ERROR_STOP=1',
                        '-qtAc', q], capture_output=True, text=True)
    if r.returncode:
        raise RuntimeError(r.stderr)
    return r.stdout.strip()


def como(sub, q):
    return sql(f"begin; set local role authenticated; set local request.jwt.claim.sub = '{sub}'; {q}; commit;")


RH, PORTEIRO, TERMINAL = ('00000000-0000-0000-0000-00000000000c', '00000000-0000-0000-0000-00000000000b',
                          '00000000-0000-0000-0000-0000000000f1')


def horario(minutos_atras):
    como(RH, "update public.config_presenca set dias_semana = '{1,2,3,4,5,6,7}', "
             f"hora_entrada = ((now() at time zone 'America/Sao_Paulo') - interval '{minutos_atras} minutes')::time")


def qr(matricula):
    return sql(f"select public.emitir_qr_token(p.id, c.id, 300) ->> 'token' from public.pessoas p "
               f"join public.credenciais_passkey c on c.pessoa_id = p.id where p.matricula = '{matricula}'")


def video(token, nome):
    caminho = f'/tmp/{nome}.y4m'
    subprocess.run(['node', os.path.join(AQUI, 'gerar-y4m.mjs'), token, caminho], check=True, capture_output=True)
    return caminho


def ok(msg):
    print('OK ', msg, flush=True)


def abrir(p, video_qr=None):
    args = ['--use-fake-device-for-media-stream', '--use-fake-ui-for-media-stream']
    if video_qr:
        args.append(f'--use-file-for-fake-video-capture={video_qr}')
    b = p.chromium.launch(executable_path='/usr/bin/google-chrome', headless=True, args=args)
    ctx = b.new_context(viewport={'width': 1366, 'height': 900}, permissions=['camera'],
                        locale='pt-BR', timezone_id='Asia/Tokyo')
    ctx.add_init_script(RELOGIO_ERRADO)
    pg = ctx.new_page()

    def console(m):
        # o servidor de teste não simula o Realtime (websocket)
        if m.type in ('error', 'warning') and not any(x in m.text for x in ('Failed to load resource', 'WebSocket', 'realtime')):
            erros.append(f'console.{m.type}: {m.text}')
    pg.on('console', console)
    pg.on('pageerror', lambda e: erros.append(f'pageerror: {e}'))
    return b, pg


def entrar(pg, email, destino):
    pg.goto(BASE + '/login.html')
    pg.fill('#email', email)
    pg.fill('input[name=senha]', SENHA)
    pg.click('#entrar')
    pg.wait_for_url(f'**/{destino}.html*')


def hora_brasilia():
    return (datetime.now(timezone.utc) - timedelta(hours=3)).strftime('%H:%M')


# ---------------- preparação do banco ----------------
sql("""
insert into auth.users (id, email) values ('00000000-0000-0000-0000-0000000000f1', 'terminal@sacchelli.com.br');
insert into public.usuarios_sistema (id, nome, perfil) values ('00000000-0000-0000-0000-0000000000f1', 'Terminal Portaria', 'terminal');
insert into public.pessoas (tipo, nome, matricula, setor_id) values
  ('funcionario', 'Ana Lima', 'F-A', '10000000-0000-0000-0000-000000000001'),
  ('funcionario', 'Bia Rocha', 'F-B', null), ('funcionario', 'Caio Prado', 'F-C', null), ('funcionario', 'Eva Mendes', 'F-E', null);
insert into public.credenciais_passkey (pessoa_id, credential_id, public_key)
  select id, 'cred-' || matricula, '\\x00'::bytea from public.pessoas where matricula like 'F-%';
""")
horario(3)
como(TERMINAL, f"select public.consumir_qr_token('{qr('F-A')}')")      # Ana: verde
horario(10)
como(TERMINAL, f"select public.consumir_qr_token('{qr('F-B')}')")      # Bia: laranja
horario(30)                                                             # daqui em diante: fora do limite
video_caio = video(qr('F-C'), 'qr-caio')
video_eva = video(qr('F-E'), 'qr-eva')

with sync_playwright() as p:
    # ===================== TERMINAL =====================
    b, pg = abrir(p, video_caio)
    entrar(pg, 'terminal@sacchelli.com.br', 'terminal')
    nav = pg.locator('nav a')
    expect(nav).to_have_count(1)
    expect(nav).to_have_text('Terminal de acesso')
    ok('terminal entra direto na tela do QR; menu só com "Terminal de acesso"')

    esperado = hora_brasilia()
    expect(pg.locator('#hora')).not_to_have_text('--:--:--')
    mostrado = pg.locator('#hora').inner_text()[:5]
    h1, h2 = (datetime.strptime(x, '%H:%M') for x in (mostrado, esperado))
    assert abs((h1 - h2).total_seconds()) <= 60, f'relógio mostra {mostrado}, servidor (Brasília) {esperado}'
    ok(f'relógio do terminal = hora do servidor em Brasília ({mostrado}), com o PC 3 h adiantado e no fuso de Tóquio')

    expect(pg.locator('#resultado')).to_contain_text('ENTRADA NÃO AUTORIZADA', timeout=25000)
    expect(pg.locator('#resultado')).to_contain_text('Caio Prado')
    expect(pg.locator('#resultado')).to_contain_text('O RH já foi avisado')
    pg.screenshot(path=f'{SHOTS}/40-terminal-fora-do-horario.png', full_page=True)
    ok('QR lido depois do limite: ENTRADA NÃO AUTORIZADA no terminal')

    for tela in ('leitor', 'logs', 'presenca', 'usuarios'):
        pg.goto(f'{BASE}/{tela}.html')
        pg.wait_for_url('**/terminal.html')
    ok('terminal é levado de volta ao QR ao tentar abrir Portaria, Histórico, Presença e Operadores')
    b.close()
    assert sql("select bloqueada and liberada_em is null from public.presencas p join public.pessoas x on x.id = p.pessoa_id where x.matricula = 'F-C'") == 't'

    # ===================== PORTEIRO: QR fora do horário + liberar =====================
    b, pg = abrir(p, video_eva)
    entrar(pg, 'porteiro@sacchelli.com.br', 'leitor')
    expect(pg.locator('nav a', has_text='Presença')).to_have_count(0)
    expect(pg.locator('#resultado')).to_contain_text('FORA DO HORÁRIO', timeout=25000)
    expect(pg.locator('#resultado')).to_contain_text('Eva Mendes')
    expect(pg.locator('#s-bloq')).to_have_text('2')
    pg.screenshot(path=f'{SHOTS}/41-portaria-fora-do-horario.png', full_page=True)
    ok('portaria: QR fora do horário mostra o aviso, o botão "Liberar entrada" e 2 aguardando liberação')

    pg.click('#resultado button:has-text("Liberar entrada")')
    expect(pg.locator('#dlg-liberar')).to_be_visible()
    pg.fill('#lib-motivo', 'ok')
    pg.click('#lib-ok')
    expect(pg.locator('#lib-msg')).to_contain_text('mínimo 5')
    pg.fill('#lib-motivo', 'RH autorizou por telefone')
    pg.click('#lib-ok')
    expect(pg.locator('#resultado')).to_contain_text('ENTRADA LIBERADA')
    expect(pg.locator('#dentro')).to_contain_text('Eva Mendes')
    expect(pg.locator('#s-bloq')).to_have_text('1')
    ok('liberação exige motivo; Eva entra e aparece em "Dentro agora"')

    # registro manual de quem está bloqueado abre a liberação direto
    pg.fill('#busca', 'Caio')
    pg.locator('#resultados li', has_text='Caio Prado').locator('button', has_text='Registrar entrada').click()
    expect(pg.locator('#dlg-liberar')).to_be_visible()
    expect(pg.locator('#lib-quem')).to_contain_text('Caio Prado')
    pg.fill('#lib-motivo', 'Trânsito na marginal, gerente autorizou')
    pg.click('#lib-ok')
    expect(pg.locator('#resultado')).to_contain_text('ENTRADA LIBERADA')
    expect(pg.locator('#s-bloq')).to_have_text('0')
    ok('registro manual de funcionário bloqueado abre a liberação com motivo')

    # horários da lista em Brasília
    linha_ana = pg.locator('#dentro tr', has_text='Ana Lima')
    hora_ana = sql("select to_char(entrada_em at time zone 'America/Sao_Paulo', 'DD/MM/YYYY, HH24:MI') from public.movimentacoes m "
                   "join public.pessoas p on p.id = m.pessoa_id where p.matricula = 'F-A'")
    expect(linha_ana).to_contain_text(hora_ana)
    expect(linha_ana).to_contain_text(re.compile(r'agora|há \d+ min'))   # com o relógio do PC seria "há 3h…"
    ok(f'"Dentro agora" mostra a entrada em Brasília ({hora_ana}) e o tempo pelo relógio do servidor')

    # ===================== VISITANTE: documento conferido =====================
    pg.goto(BASE + '/visitante.html')
    pg.fill('#doc', '11144477735')
    expect(pg.locator('#doc-info')).to_contain_text('Primeira visita')
    pg.fill('#nome', 'Paulo Visitante')
    pg.click('#enviar')
    expect(pg.locator('#msg')).to_contain_text('Confira o documento original com foto')
    pg.check('#conferido')
    pg.click('#enviar')
    expect(pg.locator('#msg')).to_contain_text('Entrada de Paulo Visitante registrada')
    expect(pg.locator('#conferido')).not_to_be_checked()
    assert sql("select documento_conferido from public.vw_movimentacoes where nome = 'Paulo Visitante'") == 't'
    pg.screenshot(path=f'{SHOTS}/42-visitante-conferencia.png', full_page=True)
    ok('visitante só entra com "Conferi o documento original com foto" marcado; fica gravado')
    b.close()

    # ===================== RH: tela Presença =====================
    b, pg = abrir(p)
    entrar(pg, 'rh@sacchelli.com.br', 'leitor')
    pg.click('nav a:has-text("Presença")')
    pg.wait_for_url('**/presenca.html')
    expect(pg.locator('#sem-corpo tr')).to_have_count(5)
    expect(pg.locator('#sem-cab th')).to_have_count(8)

    def bola_hoje(nome):
        return pg.locator('#sem-corpo tr', has_text=nome).locator('td.dia.hoje .bola')
    expect(bola_hoje('Ana Lima')).to_have_class('bola verde')
    expect(bola_hoje('Bia Rocha')).to_have_class('bola laranja')
    expect(bola_hoje('Caio Prado')).to_have_class('bola vermelho liberada')
    expect(bola_hoje('Eva Mendes')).to_have_class('bola vermelho liberada')
    expect(bola_hoje('João da Silva')).to_have_class('bola vermelho')
    expect(bola_hoje('João da Silva')).to_have_attribute('aria-label', re.compile('Não veio'))
    hora_ana = sql("select to_char(primeira_leitura_em at time zone 'America/Sao_Paulo', 'HH24:MI') from public.presencas p "
                   "join public.pessoas x on x.id = p.pessoa_id where x.matricula = 'F-A'")
    expect(pg.locator('#sem-corpo tr', has_text='Ana Lima').locator('td.dia.hoje .bola-hora')).to_have_text(hora_ana)
    expect(bola_hoje('Caio Prado')).to_have_attribute('title', re.compile('liberado: Trânsito na marginal'))
    pg.screenshot(path=f'{SHOTS}/43-presenca-bolinhas.png', full_page=True)
    ok(f'bolinhas de hoje: Ana verde ({hora_ana}, Brasília), Bia laranja, Caio e Eva vermelho liberado, João "não veio"')

    pg.fill('#f-busca', 'bia')
    expect(pg.locator('#sem-corpo tr')).to_have_count(1)
    pg.fill('#f-busca', '')
    expect(pg.locator('#sem-corpo tr')).to_have_count(5)
    pg.select_option('#f-setor', label='Compras')
    expect(pg.locator('#sem-corpo tr')).to_have_count(2)
    pg.select_option('#f-setor', value='')
    titulo = pg.locator('#sem-titulo').inner_text()
    pg.click('#sem-prox')
    expect(pg.locator('#sem-titulo')).not_to_have_text(titulo)
    expect(pg.locator('#sem-corpo .bola.verde')).to_have_count(0)
    pg.click('#sem-hoje')
    expect(pg.locator('#sem-titulo')).to_have_text(titulo)
    ok('filtros por nome e setor e navegação entre semanas')

    # alertas
    expect(pg.locator('#al-total')).to_have_text('4')
    pg.click('#al-lidos')
    expect(pg.locator('#al-lista')).to_contain_text('Nenhum alerta pendente.')
    assert sql('select count(*) from public.alertas where lido_em is null') == '0'
    ok('4 alertas (2 fora do horário + 2 liberações) e "Marcar todos como lidos"')

    # horário de entrada
    pg.fill('#cfg-hora', '07:30')
    pg.fill('#cfg-tol', '20')
    pg.fill('#cfg-lim', '10')
    pg.click('#cfg-salvar')
    expect(pg.locator('#cfg-msg')).to_contain_text('limite deve ser maior')
    pg.fill('#cfg-tol', '5')
    pg.fill('#cfg-lim', '15')
    for d in ('6', '7'):
        pg.uncheck(f'#cfg-dias input[value="{d}"]')
    pg.click('#cfg-salvar')
    expect(pg.locator('#cfg-msg')).to_contain_text('Horário salvo')
    assert sql("select hora_entrada || ' ' || dias_semana::text from public.config_presenca") == '07:30:00 {1,2,3,4,5}'
    expect(pg.locator('#sem-cab th')).to_have_count(6)
    ok('horário 07:30, seg a sex salvo; validação limite ≥ tolerância; semana passa a ter 5 colunas')

    # feriados
    pg.fill('#fer-data', '2026-12-25')
    pg.fill('#fer-desc', 'Natal')
    pg.click('#form-fer button[type=submit]')
    expect(pg.locator('#fer-lista')).to_contain_text('25/12/2026')
    pg.fill('#fer-data', '2026-12-25')
    pg.fill('#fer-desc', 'Repetido')
    pg.click('#form-fer button[type=submit]')
    expect(pg.locator('#aviso')).to_contain_text('Já existe um feriado nessa data')
    item = pg.locator('#fer-lista li', has_text='Natal')
    item.locator('button').click()
    item.locator('button').click()
    expect(pg.locator('#fer-lista')).to_contain_text('Nenhum feriado cadastrado.')
    ok('feriado: adicionar, recusar data repetida e excluir (dois cliques)')

    # ausências
    pg.select_option('#aus-pessoa', label='Bia Rocha · mat. F-B')
    pg.select_option('#aus-tipo', 'ferias')
    pg.fill('#aus-inicio', '2026-12-10')
    pg.fill('#aus-fim', '2026-12-05')
    pg.click('#form-aus button[type=submit]')
    expect(pg.locator('#aus-msg')).to_contain_text('antes da inicial')
    pg.fill('#aus-fim', '2026-12-20')
    pg.click('#form-aus button[type=submit]')
    expect(pg.locator('#aus-lista')).to_contain_text('Bia Rocha')
    expect(pg.locator('#aus-lista')).to_contain_text('Férias · 10/12/2026 a 20/12/2026')
    pg.screenshot(path=f'{SHOTS}/44-presenca-config.png', full_page=True)
    item = pg.locator('#aus-lista li', has_text='Bia Rocha')
    item.locator('button').click()
    item.locator('button').click()
    expect(pg.locator('#aus-lista')).to_contain_text('Nenhuma ausência')
    ok('ausência: validação do período, lançar férias e excluir')

    # histórico: filtro "de hoje" pela data de Brasília
    pg.goto(BASE + '/logs.html')
    hoje = sql("select to_char(now() at time zone 'America/Sao_Paulo', 'YYYY-MM-DD')")
    pg.fill('#de', hoje)
    pg.fill('#ate', hoje)
    pg.locator('#ate').dispatch_event('change')
    expect(pg.locator('#info')).to_contain_text(' de ' + sql(
        "select count(*) from public.movimentacoes where (entrada_em at time zone 'America/Sao_Paulo')::date = "
        "(now() at time zone 'America/Sao_Paulo')::date"))
    ok('histórico: filtro de data usa o dia de Brasília (PC em Tóquio)')
    b.close()

    # ===================== ADMIN: perfil terminal =====================
    b, pg = abrir(p)
    entrar(pg, 'admin@sacchelli.com.br', 'leitor')
    pg.goto(BASE + '/usuarios.html')
    expect(pg.locator('#form-novo select[name=perfil] option[value=terminal]')).to_have_count(1)
    expect(pg.locator('#tbody, table').first).to_contain_text('Terminal Portaria')
    ok('Operadores: perfil "Terminal" disponível e o terminal aparece na lista')
    b.close()

if erros:
    print('\n'.join(erros))
    raise SystemExit('FALHOU: erros no console')
print('FIM: teste do navegador (presença) passou')
