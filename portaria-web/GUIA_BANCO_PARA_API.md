# SafeAccess Sacchelli · Guia do banco para quem vai fazer a API

**Banco:** PostgreSQL no **Supabase**
**Scripts (rodar nesta ordem, no SQL Editor do Supabase):**
1. `20261109000000_schema_inicial.sql`: tabelas, regras, auditoria, RLS
2. `20261111000000_login_funcionario_qr.sql`: login do funcionário, QR e entrada/saída
3. `20261117000000_portaria_web.sql` (no projeto: `banco/03_portaria_web.sql`): funções da tela web da portaria e gestão de operadores
4. `20261118000000_funcionarios.sql` (no projeto: `banco/04_funcionarios.sql`): cadastro de funcionários pelo RH e convite do celular
5. `20261119000000_passkey.sql` (no projeto: `banco/05_passkey.sql`): funções do Face ID (passkey) usadas pela Edge Function `app-passkey`
6. `20261130000000_perfil_terminal.sql` (no projeto: `banco/06_perfil_terminal.sql`): perfil **terminal**. **Rodar sozinha**, numa execução separada
7. `20261130000100_presenca.sql` (no projeto: `banco/07_presenca.sql`): controle de presença, limite de horário, alertas, bolinhas, documento conferido
8. `20261210000000_painel.sql` (no projeto: `banco/08_painel.sql`): painel gerencial e ficha do funcionário. **Só leitura**: não cria tabela nem altera dados

No repositório, os oito ficam em `portaria-web/supabase/migrations/`.

**Diagrama:** `safeaccess.dbml` (abre em dbdiagram.io)

> ⚠️ O script 01 começa com um bloco **RESET** que apaga as tabelas, para poder rodar de novo.
> Use só em desenvolvimento e remova antes de produção. Os scripts 02 a 07 podem ser repetidos sem apagar nada.
>
> ⚠️ A 06 só adiciona um valor ao tipo `perfil_usuario`. O PostgreSQL só deixa usar esse valor
> depois do commit, então rode a 06, espere terminar, e só então rode a 07.

**Depois da 07:** abra a tela **Presença** (RH/admin) e preencha o **horário de entrada**.
Enquanto ele estiver vazio, não há cores nem bloqueio (as entradas funcionam normalmente).

---

## 1. Visão geral

| Cliente | Quem usa | Como acessa o banco |
|---|---|---|
| **Web app da portaria** (notebook) | Operadores: porteiro, RH, admin | `supabase-js` (chave **publicável**) + login; RLS por perfil |
| **Terminal de acesso** (computador da entrada) | Login com perfil `terminal` | `supabase-js` + login; só `consumir_qr_token()` e `agora_servidor()` |
| **App do funcionário** (PWA, celular) | Funcionários | `supabase-js` (chave **publicável**) + login para **ler os próprios dados**; Face ID e QR só via **Edge Functions** |

A chave secreta (`sb_secret_...` ou a `service_role` legada) só existe nas **Edge Functions**. Nunca vai para o navegador nem para o celular.
O Supabase está substituindo as chaves `anon` e `service_role` pelas chaves publicável e secreta.

### Perfis
| Perfil | O que faz |
|---|---|
| `terminal` | Só lê o QR (tela `terminal.html`). `perfil_atual()` devolve **null** para ele, então todas as policies e funções que exigem operador já o bloqueiam. |
| `porteiro` | Portaria: QR, registro manual, visitantes, histórico, **liberação com motivo** de quem passou do horário. |
| `rh` | Tudo do porteiro + funcionários, presença (bolinhas, horário, feriados, ausências), alertas, auditoria. |
| `admin` | Tudo do RH + operadores. |

### Fluxo do funcionário
```
RH (web): cadastra funcionário ──► rh-acesso-funcionario ──► login (matrícula + senha inicial) + convite (QR/link)
App: abre o convite ──► cadastra Face ID (passkey) ──► passkey-registro-* valida o convite
App: matrícula + senha ──► Supabase Auth (e-mail sintético)
App: "Solicitar acesso" ──► Face ID (passkey) ──► Edge Function valida
                                                  └► emitir_qr_token() ──► token (60 s) ──► QR na tela
Terminal ou portaria: câmera lê o QR ──► consumir_qr_token(token)
   ├─ dentro ──► SAÍDA (nunca bloqueada)
   └─ fora ──► dentro do limite? ──► ENTRADA (presença do dia gravada: verde/laranja)
                └─ passou do limite ──► NEGADA: presença "fora_limite" gravada + alerta ao RH
                                        └─ porteiro: liberar_entrada_funcionario(pessoa, motivo)
App: consulta qr_tokens.resultado ──► "entrada", "saida" ou "fora_do_horario"
```

## 2. Login do funcionário (convenção importante)

- O Supabase Auth exige e-mail. Usamos um e-mail **sintético** a partir da matrícula, **em minúsculas**:
  **`<matricula>@funcionarios.sacchelli.com.br`** (ex.: `024681@funcionarios.sacchelli.com.br`).
  O app deve montar o e-mail do mesmo jeito: `matricula.trim().toLowerCase() + '@funcionarios.sacchelli.com.br'`.
- Matrícula: só letras, números, ponto, hífen e sublinhado (até 30). Depois de criado o login, a matrícula não muda (04).
- Nenhum e-mail é enviado. Contas criadas pela API admin com `email_confirm: true`.
- A senha inicial é gerada pela Edge Function (10 caracteres, sem 0/O/1/l/I) e aparece **uma vez** para o RH.
  O login fica com `user_metadata.trocar_senha = true`: o app deve pedir a troca no primeiro acesso
  (`supabase.auth.updateUser({ password, data: { trocar_senha: false } })`).
- "Esqueci minha senha" = procurar o RH, que usa **Redefinir senha** na tela Funcionários.
- A conta é ligada à pessoa pela coluna `pessoas.auth_user_id`, gravada **só** pela função
  `vincular_login_funcionario()` (service_role). Operadores não conseguem alterar essa coluna.
- O domínio `@funcionarios.sacchelli.com.br` é recusado na criação de operadores.

### Convite para cadastrar o celular
- Link: **`<APP_URL>/convite#<token>`**. O token (64 caracteres hexadecimais) vai depois do `#`,
  então não chega ao servidor do Vercel nem aparece em logs de acesso.
- O banco guarda só `sha256(token)` em hexadecimal, em `convites_passkey.token_hash`.
  Para validar: `encode(sha256(convert_to(token, 'UTF8')), 'hex')`, o mesmo cálculo do QR.
- Validade: 24 h. Um convite válido por vez: gerar outro invalida o anterior.
- Ao concluir o cadastro do Face ID, a Edge Function deve gravar `usado_em = now()` no convite.

## 3. Tabelas

| Tabela | Conteúdo | Operadores | Funcionário |
|---|---|---|---|
| `setores` | Setores | leem; RH/admin editam | lê |
| `usuarios_sistema` | Operadores, terminais e perfil | leem nomes; admin altera só `nome`, `perfil` e `ativo` (nunca apaga) | — |
| `pessoas` | Funcionários e externos (`tipo`) | leem; porteiro só cadastra externos; RH/admin cadastram funcionários | lê **só a própria linha** |
| `movimentacoes` | Uma linha por passagem (`saida_em null` = dentro). `documento_conferido` (07) | leem; **gravam só pelas funções** (07) | lê **só as próprias** |
| `credenciais_passkey` | Passkeys (chave pública) | RH/admin listam/revogam | vê e revoga **as próprias** |
| `convites_passkey` | Convite de cadastro do celular (hash) | — | — (Edge Function) |
| `desafios_webauthn` | Challenges WebAuthn | — | — (Edge Function) |
| `qr_tokens` | Token do QR (hash, uso único). `resultado` (07) | — | lê **status dos próprios** (sem o hash) |
| `auditoria` | Log automático | RH/admin leem | — |
| `config_presenca` (07) | **Uma linha**: `hora_entrada`, `tolerancia_min` (5), `limite_min` (15), `bloquear_fora_limite`, `dias_semana` (ISO, 1 = seg) | leem; RH/admin alteram | — |
| `feriados` (07) | Datas sem expediente | leem; RH/admin mantêm | — |
| `ausencias` (07) | Férias, folga, afastamento, outro (**sem motivo**, LGPD) | RH/admin | lê as próprias |
| `presencas` (07) | 1 por funcionário por dia: 1ª chegada (hora do servidor), `status`, bloqueio, liberação. **Imutável** | leem (ninguém grava pela API) | lê as próprias |
| `alertas` (07) | Fora do horário e liberações | leem (porteiro também); RH/admin marcam como lidos | — |

**Views** (respeitam o RLS de quem consulta):
- `vw_movimentacoes`: histórico com nome, setor, operador, `documento_final`, `dentro`, `documento_conferido` e `observacao`.
- `vw_pessoas_dentro`: quem está dentro agora.

## 4. Funções (RPC)

| Função | Quem chama | O que faz |
|---|---|---|
| `consumir_qr_token(token)` | Portaria **ou terminal**, ao ler o QR | Valida e registra numa transação. Dentro → saída. Fora → aplica o limite. Retorna `{status, tipo, pessoa:{nome, matricula, setor}, presenca}`. Status: `autorizado`, `fora_do_horario` (+ `pessoa_id`, `chegada_em`), `invalido`, `ja_usado`, `expirado`, `revogado`, `inativo` |
| `registrar_entrada(pessoa_id, setor_destino_id, pessoa_visitada, motivo, observacao, documento_conferido)` | Portaria | **Só entrada**: erro se a pessoa já está dentro. **Externo exige `p_documento_conferido = true`** (07). Funcionário depois do limite: erro pedindo "Liberar entrada" |
| `registrar_saida(movimentacao_id)` | Portaria | Fecha uma movimentação aberta; avisa se outro operador já fechou |
| `registrar_entrada_externo(tipo, nome, documento_tipo, documento, empresa, setor, visitada, motivo, observacao, documento_conferido)` | Portaria | Procura pelo documento, cadastra se não existir e registra a entrada, tudo numa transação. **Exige `p_documento_conferido = true`** (07) |
| `liberar_entrada_funcionario(pessoa_id, motivo)` | Porteiro, RH, admin (07) | Só para funcionário **bloqueado** (passou do limite). Motivo de 5 a 300 caracteres. Grava quem liberou, alerta o RH e registra a entrada |
| `espelho_semana(inicio, setor_id, termo)` | RH/admin (07) | Bolinhas: uma linha por funcionário ativo com `dias` = `[{data, status, chegada_em, prevista, bloqueada, liberada, motivo_liberacao}]` (dias de trabalho configurados da semana de `inicio`) |
| `painel_gerencial(inicio, fim)` | RH/admin (08) | Indicadores do período (até 93 dias): `totais`, `presenca` (no_horario, atrasado, fora_limite, falta, liberadas, ausencias, pontualidade), `por_dia`, `por_hora`, `por_tipo`, `visitas_por_setor`, `por_setor`, `ranking` (8 com mais atrasos/faltas) |
| `ficha_funcionario(pessoa_id, inicio, fim)` | RH/admin (08) | Tudo de um funcionário no período: `pessoa` (só o final do documento), `dentro`, `aparelhos`, `resumo`, `dias` (mesmos status das bolinhas, todos os dias do calendário), `movimentacoes` (até 500) e `alertas` |
| `marcar_alertas_lidos(ids[])` | RH/admin (07) | Marca alertas como lidos (grava quem leu) |
| `agora_servidor()` | Qualquer logado (07) | `{agora, hoje, fuso}`: hora oficial. As telas não usam o relógio do computador |
| `buscar_pessoas(termo, limite)` | Portaria | Busca por nome, matrícula ou documento completo; devolve só `documento_final` e se está dentro |
| `resumo_portaria()` | Portaria | Entradas e saídas de hoje (fuso de São Paulo), dentro agora, externos dentro, dentro há mais de 12 h, **atrasados e bloqueados hoje** (07) |
| `registrar_passagem(...)` | **Só servidor** (desde a 07) | Alterna entrada/saída. Não é usada pelas telas nem pelo QR |
| `listar_operadores()` | Admin | Operadores com e-mail e último acesso (`auth.users`) |
| `listar_funcionarios()` | RH/admin (04) | Funcionários com setor, final do CPF, login, último acesso, celulares e convite pendente |
| `emitir_convite_passkey(pessoa_id, criado_por, validade_horas=24)` | **Só Edge Function** (04) | Gera o convite, invalida os anteriores, guarda só o hash |
| `convite_valido`, `consumir_desafio_webauthn`, `registrar_credencial_passkey`, `credencial_para_autenticar`, `atualizar_contador_passkey` | **Só Edge Function** (05) | Face ID (ver migration 05) |
| `emitir_qr_token(pessoa_id, credencial_id, validade=60)` | **Só Edge Function** (após validar o Face ID) | Gera o token, invalida QRs anteriores, guarda só o hash |
| `vincular_login_funcionario(pessoa_id, auth_user_id)` | **Só Edge Function** | Liga o login ao funcionário |
| `buscar_pessoa_por_documento(tipo, documento)` | Portaria | Busca sem expor o documento |
| `perfil_atual()` | Qualquer logado | Perfil do **operador da portaria** (admin, rh, porteiro). **null para o terminal** (07) |
| `eh_terminal()` / `pessoa_atual_id()` | Qualquer logado | É o terminal? / id do funcionário logado |
| `limpar_temporarios()` | **Só service_role / pg_cron** | Apaga desafios, QRs não usados e convites vencidos |

Funções internas da 07 (`_status_chegada`, `_motivo_sem_jornada`, `_avaliar_chegada`, `_registrar_bloqueio`, `_criar_alerta`) e da 08 (`_dias_presenca`, `_conferir_periodo_rh`)
não podem ser chamadas pela API.

**Conteúdo do QR Code:** só o `token` (64 caracteres hexadecimais).

### Status das bolinhas (`espelho_semana`)
| Status | Cor | Quando |
|---|---|---|
| `no_horario` | verde | chegou até `hora_entrada + tolerancia_min` (minutos inteiros: 08:05:59 conta como 5) |
| `atrasado` | laranja | até `hora_entrada + limite_min` |
| `fora_limite` | vermelho | depois do limite (`liberada = true` se o porteiro liberou) |
| `falta` | vermelho | dia passado sem chegada, ou hoje depois do limite |
| `aguardando`, `futuro`, `sem_cadastro`, `sem_jornada` | vazio | ainda dá tempo / dia futuro / antes do cadastro / horário não configurado |
| `fim_de_semana`, `feriado`, `ferias`, `folga`, `afastamento`, `outro` | cinza | sem expediente para a pessoa |

## 5. Edge Functions

| Função | Situação | Passos |
|---|---|---|
| `admin-criar-operador` | **pronta** (aceita o perfil `terminal` desde a 07) | Confere se quem chama é admin → `auth.admin.createUser` → grava `usuarios_sistema` como o admin (fica na auditoria); desfaz o login se falhar |
| `rh-acesso-funcionario` | **pronta** (secret `APP_URL` obrigatório) | Só RH/admin. `acao: 'criar'` → login (e-mail sintético + senha inicial) → `vincular_login_funcionario` → `emitir_convite_passkey` → devolve `{matricula, senha, convite:{link, expira_em}}`. `'novo_convite'` → só o convite. `'redefinir_senha'` → nova senha inicial |
| `app-passkey` | **pronta** (usa `APP_URL`; `RP_ID` opcional) | Só funcionário ativo logado no app. `registro-opcoes` / `registro-verificar` (com o token do convite): valida o convite → challenge → `@simplewebauthn/server` 14 confere → `registrar_credencial_passkey`. `auth-opcoes` / `auth-verificar`: challenge → confere a assinatura → `atualizar_contador_passkey` → **`emitir_qr_token`** (60 s) → devolve `{token, qr_token_id, validade_segundos}` |

As três funções ficam em `portaria-web/supabase/functions/`.
O app acompanha a leitura consultando `qr_tokens` (próprio, a cada 2 s): quando `usado_em` aparece,
usa `resultado` (`entrada`, `saida` ou `fora_do_horario`). QRs anteriores à 07 não têm `resultado`:
aí compara `movimentacoes.entrada_em` com `qr_tokens.emitido_em`.

Chaves dentro das Edge Functions: ler `SUPABASE_SECRET_KEYS` / `SUPABASE_PUBLISHABLE_KEYS` (JSON, chave `default`),
com as legadas `SUPABASE_SERVICE_ROLE_KEY` / `SUPABASE_ANON_KEY` como reserva.

**RP ID do WebAuthn = domínio fixo do app** (ex.: `safeaccess-sacchelli.vercel.app`).
Se o domínio mudar, as passkeys param de funcionar. `APP_URL` deve ser esse mesmo domínio.

## 6. Regras que o BANCO já garante (a API não precisa repetir)

- CPF validado (dígitos verificadores), normalizado e sem duplicidade. **Não** confirma que o CPF existe
  nem que é da pessoa: por isso a conferência do documento com foto é obrigatória para externos (07).
- `pessoas.documento` não pode ser lido pela API: use `documento_final`. Em `select`, liste
  as colunas (`select('*')` falha em `pessoas` e `qr_tokens`).
- Horários de entrada, saída e presença sempre do servidor; operador = usuário logado.
- Uma entrada aberta por pessoa; saída registrada não muda (só admin); movimentação não pode ser apagada.
- Entradas só pelas funções (insert direto em `movimentacoes` negado desde a 07).
- QR: uso único, validade, um válido por vez, aparelho revogado bloqueado. QR negado por horário também é queimado.
- Aparelho revogado não pode ser reativado.
- Operador não altera o próprio perfil nem se desativa; sempre sobra pelo menos um admin ativo (03).
- Limites de tamanho em pessoa visitada, motivo, observação e empresa (03).
- Matrícula com formato válido para login, e travada depois que o funcionário tem login (04).
- Convite: só hash gravado, um válido por vez, validade de 1 a 168 h (04).
- **Presença (07):** toda entrada de funcionário passa por um trigger: bloqueia depois do limite (se configurado),
  grava a 1ª chegada do dia com a configuração da época copiada na linha, e a linha nunca muda
  (só a liberação, o contador de tentativas e a ligação com a movimentação). Ninguém apaga.
  Feriado, fim de semana e ausência: sem presença e sem bloqueio. **A saída nunca é bloqueada.**
- **Terminal (07):** não lê pessoas, movimentações, presenças, alertas nem setores; não registra entrada manual.
- Auditoria automática (sem documento completo nem chave pública), incluindo configuração, feriados, ausências e presenças.

## 7. Primeiro acesso (criar o admin)

1. Supabase → Authentication → Users → **Add user**.
2. No SQL Editor:
   ```sql
   insert into public.usuarios_sistema (id, nome, perfil)
   select id, 'Nome do Admin', 'admin' from auth.users where email = 'EMAIL_AQUI';
   ```
3. Nas configurações de Authentication, desativar **Allow new users to sign up**.
4. (Opcional) Database → Extensions → **pg_cron**, e agendar:
   `select cron.schedule('limpeza-safeaccess', '0 3 * * *', 'select public.limpar_temporarios()');`

Depois disso, os demais operadores (e o **terminal**) são criados pela tela **Operadores**, e os funcionários pela tela **Funcionários** do web da portaria.

## 8. Pendências

- [x] Tela da portaria (leitura do QR pela câmera + registro manual): web da portaria + migration 03.
- [x] Tela Funcionários + `rh-acesso-funcionario` + migration 04.
- [x] App do funcionário instalável (PWA: manifest, service worker, ícones).
- [x] Login real no app (matrícula + senha, troca obrigatória) — testado no Supabase real.
- [x] `app-passkey` + telas do app (convite, Face ID, QR de 60 s, resultado, celulares no Perfil).
- [x] Perfil terminal, hora do servidor, limite de 15 min com alerta ao RH, bolinhas, documento conferido (06 e 07).
- [x] Painel gerencial e ficha do funcionário (08).
- [ ] Rodar a 06, a 07 e a 08 no **Supabase real** e configurar o horário de entrada.
- [ ] Testar o Face ID em celulares reais (Android e iPhone) no endereço definitivo.
- [ ] Testar a migration 05 e a `app-passkey` no **Supabase real**.
- [ ] **Justificativas** de atraso/falta pelo app + aprovação do RH.
- [ ] **Ajuste do horário pelo RH** (sistema fora do ar): registro de ajuste ao lado da presença, original preservado.
- [ ] **Câmera ao vivo** do terminal no computador do porteiro (WebRTC, sem gravar).
- [ ] Decidir se visitante terá QR (hoje entra por registro manual).
- [ ] Política de retenção LGPD (anonimizar visitantes após X meses; prazo de guarda de presenças e alertas).
- [ ] Rotina de backup (o plano gratuito do Supabase não tem backup restaurável).

## 9. Testes já feitos

Os scripts foram executados em **PostgreSQL 16** num ambiente que imita o Supabase
(papéis `anon`/`authenticated`/`service_role` e `auth.uid()`), inclusive rodando de novo
para conferir que podem ser repetidos. Foram verificados, entre outros:
- **01:** CPF inválido e duplicado, documento ilegível, horário forjado sobrescrito, entrada
  duplicada bloqueada, saída e DELETE bloqueados, `anon` e usuário sem perfil sem acesso.
- **02:** fluxo do QR (entrada → reuso bloqueado → saída), QR substituído, vencido, inválido
  e com aparelho revogado; funcionário vê só os próprios dados e não lê documento nem hash;
  funcionário não registra passagem nem emite QR; outra funcionária não vê nada do colega;
  porteiro não grava `auth_user_id`; limpeza só pelo servidor. Os testes do 01 continuaram passando com o 02 aplicado.
- **03:** visitante novo e recorrente (cadastro reaproveitado, empresa atualizada), entrada
  repetida bloqueada sem gravar nada, saída repetida avisada, CPF/documento/setor inválidos,
  textos longos, busca com curingas escapados, resumo do dia, porteiro sem gestão de operadores,
  admin sem alterar a si mesmo nem `id`, último admin protegido, funcionário e `anon` sem acesso,
  auditoria com o operador correto (28 verificações). Web da portaria testado no Chrome headless
  com câmera falsa lendo um QR emitido pelo banco (22 verificações), com PostgREST/Auth simulados.
- **04:** RH cadastra funcionário; matrícula inválida e repetida recusadas; lista com login,
  celulares e convite; matrícula travada só para quem tem login; convite só pela Edge Function,
  só para funcionário com login, só criado por RH/admin, só hash gravado, um válido por vez;
  RH revoga celular; porteiro sem lista e sem cadastrar funcionário (15 verificações). Tela
  Funcionários + `rh-acesso-funcionario` (rodando em Deno) testadas no Chrome headless (13 verificações).
- **05:** convite só do dono e só com o hash certo; registro grava o celular e queima o convite;
  contador nunca diminui; desafio de uso único; celular revogado e funcionário inativo barrados (16).
  Ciclo completo no Chrome com **autenticador virtual** (11 verificações).
- **06/07** (`testes/banco/50_testes_presenca.sql`, 23 cenários): limites exatos (5 min verde,
  15 laranja, 16 vermelho); sem horário configurado nada muda; porteiro não altera a configuração;
  terminal lê o QR (verde), saída pelo QR, reentrada não duplica a presença; 10 min = laranja;
  30 min = negado, QR queimado, tentativa gravada, **1 alerta só** em várias tentativas; manual barrado;
  liberação exige motivo e grava quem liberou; liberação direta registra o atraso; terminal sem acesso
  a pessoas, histórico, presenças, alertas, setores e funções do porteiro; presença imutável
  (nem admin nem superusuário); funções internas fechadas; insert direto em `movimentacoes` negado;
  documento conferido obrigatório (novo e recorrente); feriado e férias sem bloqueio; bolinhas com
  todos os status e filtros; alertas e resumo; bloqueio desligado; funcionário vê só a própria
  presença; auditoria. Os testes 20, 30 e 40 continuaram passando com a 07 aplicada.
  Telas no Chrome headless com o **PC 3 h adiantado e no fuso de Tóquio** (18 verificações):
  terminal, relógio do servidor, QR fora do horário, liberação, documento conferido, bolinhas,
  alertas, configuração, feriados, ausências e filtro de data. O teste antigo (22) continuou passando.

No Supabase real já foram testados: migrations 01 a 04, `rh-acesso-funcionario` e o login do app.
**Ainda não testados no Supabase real:** migrations 05, 06, 07 e 08, `app-passkey` e o Realtime dos alertas.
