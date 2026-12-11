# SafeAccess Sacchelli · Web da portaria

Sistema web usado no computador da portaria pelos operadores (porteiro, RH, admin)
e pelo computador da entrada que só lê o QR (perfil **terminal**).
É HTML, CSS e JavaScript puros, sem build: basta publicar a pasta **`web/`** num servidor com HTTPS.
Os dados ficam no Supabase, e as regras de negócio ficam no banco.

## Telas

| Arquivo (`web/`) | Quem usa | O que faz |
|---|---|---|
| `login.html` | todos | Login do operador (Supabase Auth). Login de funcionário do app e operador inativo são barrados. O terminal vai direto para `terminal.html`. |
| `terminal.html` | terminal | **Só** a leitura do QR, com relógio do servidor. Não vê pessoas, histórico nem relatórios (garantido pelo banco). |
| `leitor.html` | porteiro, RH, admin | Leitura do QR pela câmera, registro manual (busca por nome, matrícula ou documento), lista de quem está **dentro agora**, saída em dois cliques e **liberação com motivo** de quem passou do horário limite. |
| `visitante.html` | porteiro, RH, admin | Cadastro de visitante, prestador ou fornecedor e registro da entrada, com a confirmação **"Conferi o documento original com foto"** obrigatória. Se o documento já existe, o cadastro é reaproveitado. |
| `logs.html` | porteiro, RH, admin | Histórico com filtros no servidor, paginação, resumo do dia e exportação CSV **sem documento**. |
| `painel.html` | RH, admin | **Painel gerencial** do período (hoje, 7 ou 30 dias, mês, mês passado ou datas livres, até 93 dias): entradas, pessoas, pontualidade, atrasos, faltas, permanência média, gráfico de chegadas por dia e de entradas por hora, entradas por tipo, visitas por setor, ranking de atrasos e faltas e pontualidade por setor. Exporta CSV. |
| `presenca.html` | RH, admin | **Bolinhas** da semana por funcionário (verde, laranja, vermelho, vazio, cinza), alertas, horário de entrada/tolerância/limite, feriados e férias/folgas/afastamentos. |
| `funcionarios.html` | RH, admin | Cadastro de funcionários e liberação do acesso ao app: senha inicial, convite com QR para cadastrar o celular, novo convite, redefinir senha e revogar celular. |
| `funcionario.html?id=…` | RH, admin | **Ficha do funcionário** (aberta por Funcionários, Presença ou Painel): situação agora, acesso ao app, calendário do mês com as cores da presença, pontualidade, atrasos, faltas, chegada média, tempo médio na empresa, celulares, ocorrências e entradas e saídas do mês. Exporta CSV. |
| `usuarios.html` | admin | Lista de operadores com e-mail e último acesso, criação, troca de perfil e ativação/desativação. |

## Estrutura

```
web/                    ← SÓ esta pasta vai para a hospedagem
  *.html
  css/style.css
  js/config.js          ← URL e chave PUBLICÁVEL do Supabase (preencher)
  js/api.js             ← única camada que fala com o Supabase
  js/comum.js           ← menu, sessão, avisos, paginação, CSV, CPF
  js/leitor-qr.js       ← câmera + leitura de QR (jsQR; nativo quando existir)
  js/<tela>.js          ← lógica de cada tela
  vendor/               ← supabase-js 2.119.0 e jsQR 1.4.0 (locais, sem CDN)
supabase/migrations/20261109000000_schema_inicial.sql      ← migration 01
supabase/migrations/20261111000000_login_funcionario_qr.sql ← migration 02
supabase/migrations/20261117000000_portaria_web.sql         ← migration 03
supabase/migrations/20261118000000_funcionarios.sql         ← migration 04
supabase/migrations/20261119000000_passkey.sql              ← migration 05 (Face ID do app)
supabase/migrations/20261130000000_perfil_terminal.sql      ← migration 06 (perfil terminal; rodar SOZINHA antes da 07)
supabase/migrations/20261130000100_presenca.sql             ← migration 07 (presença, limite de horário, alertas)
supabase/migrations/20261210000000_painel.sql               ← migration 08 (painel e ficha do funcionário; só leitura)
supabase/functions/admin-criar-operador/index.ts            ← Edge Function (operadores)
supabase/functions/rh-acesso-funcionario/index.ts           ← Edge Function (acesso dos funcionários)
supabase/functions/app-passkey/index.ts                     ← Edge Function (Face ID e QR do app)
testes/                 ← testes do banco e do navegador (não publicar)
```

## Instalação

1. **Banco:** rode as migrations da pasta `supabase/migrations` em ordem (01 → 02 → … → 08)
   no SQL Editor (ou `supabase db push`). As migrations 02 a 08 podem ser executadas mais de uma vez.
   **Rode a 06 numa execução separada** e só depois a 07 (o PostgreSQL só aceita usar o perfil
   novo depois que a 06 foi confirmada).
   Depois da 07, abra **Presença** e preencha o **horário de entrada**: até lá não há cores nem bloqueio.
2. **Setores:** cadastre os setores de destino no Table Editor (tabela `setores`) ou por SQL:
   `insert into public.setores (nome) values ('Compras'), ('Produção'), ('Expedição');`
3. **Primeiro admin:** siga a seção 7 do `GUIA_BANCO_PARA_API.md`. Em
   configurações de Authentication do Supabase, **desative a opção "Allow new users to sign up"**.
4. **Chaves:** em `web/js/config.js`, coloque a URL do projeto e a **chave publicável**
   (`sb_publishable_...`, em Project Settings → API Keys). Ela é pública por natureza,
   porque quem protege os dados é o RLS. **Nunca** coloque ali a secret key ou a service_role.
   O Supabase está substituindo as chaves `anon` e `service_role` pelas novas.
   A anon ainda funciona, mas use a publicável.
5. **Edge Functions** ("Novo operador" e acesso dos funcionários):
   ```bash
   supabase functions deploy admin-criar-operador
   supabase functions deploy rh-acesso-funcionario
   supabase functions deploy app-passkey
   # obrigatório: endereço do app do funcionário (vai no link do convite)
   supabase secrets set APP_URL=https://endereco-do-app.vercel.app
   # opcional: restringe o CORS ao seu domínio
   supabase secrets set ORIGENS_PERMITIDAS=https://safeaccess-portaria.vercel.app
   ```
   A função lê as chaves novas (`SUPABASE_SECRET_KEYS`) ou as legadas (`SUPABASE_SERVICE_ROLE_KEY`),
   que o próprio Supabase injeta.
6. **Publicar:** qualquer hospedagem estática com HTTPS (Vercel, Netlify, Cloudflare Pages ou
   um IIS/nginx na rede interna). **A câmera só funciona em HTTPS** (ou `localhost`).
   No Vercel: importe o projeto com **Root Directory = `web`**, preset "Other", sem comando de build.

## Segurança e LGPD (o que já está aplicado)

- Login individual. Sessão no `sessionStorage`: ao fechar o navegador, sai do sistema
  (o computador da portaria é compartilhado).
- Todas as regras são reforçadas no banco: horário do servidor, operador logado como autor,
  uma entrada aberta por pessoa, CPF validado, saída que não vira entrada, RLS por perfil
  e auditoria automática.
- O documento completo **nunca** chega ao navegador. A busca por documento é feita dentro
  do banco, e as telas mostram só os 4 últimos dígitos. O CSV não leva documento.
- CSP em todas as páginas: só roda script do próprio site e só conecta ao Supabase.
  Bibliotecas locais, sem CDN e sem Google Fonts, o que também evita enviar o IP da portaria a terceiros.
- QR de uso único, validado no servidor. Se o QR continuar na frente da câmera, não é consultado de novo.
- Saída em dois cliques ("Registrar saída" → "Confirmar saída?").
- **Hora oficial = hora do servidor**, sempre no fuso de Brasília. As telas medem a diferença para o
  relógio do computador (`agora_servidor()`) e mostram datas com `timeZone: America/Sao_Paulo`;
  o banco grava todos os horários com `now()`. Um PC com relógio ou fuso errado não muda nada.
- **Limite de horário** (migration 07): toda entrada de funcionário passa por um trigger. Depois do
  limite, a entrada é negada, a tentativa fica gravada (presença imutável) e o RH recebe um alerta.
  O porteiro só libera informando o motivo. A **saída nunca é bloqueada**.
- **Terminal:** `perfil_atual()` devolve `null` para ele, então todas as policies e funções
  que exigem operador já o bloqueiam. Ele só chama `consumir_qr_token()` e `agora_servidor()`.

> Se usar domínio próprio no Supabase (custom domain), acrescente esse domínio no
> `connect-src` da CSP de cada `.html`.

## Testes realizados

- **Banco:** PostgreSQL 16 imitando o Supabase (papéis `anon`, `authenticated` e `service_role`
  e `auth.uid()`). As migrations 01, 02 e 03 foram aplicadas, e a 03 foi reaplicada.
  São 28 verificações em `testes/banco/20_testes.sql`: visitante novo e recorrente,
  entrada duplicada bloqueada, saída repetida, CPF inválido, setor inativo, rollback,
  busca com curingas, resumo do dia, permissões de porteiro, admin, funcionário e anon,
  último admin protegido e auditoria.
- **Presença (migration 07):** `testes/banco/50_testes_presenca.sql`, 23 cenários: limites exatos
  (5 min verde, 15 laranja, 16 vermelho), terminal sem acesso a nada além do QR, bloqueio com
  tentativa gravada e 1 alerta só, liberação com motivo, presença imutável (nem admin nem
  superusuário alteram), documento conferido, feriado, férias, bolinhas, alertas e auditoria.
  Os testes 20, 30 e 40 continuam passando com a 07 aplicada.
- **Painel e ficha (migration 08):** `testes/banco/60_testes_painel.sql`, 21 verificações: totais,
  pontualidade, faltas (sem contar inativos, dias antes do cadastro, feriados e férias), gráficos por
  dia e por hora (Brasília), ranking, setores, ficha com liberação, tempo na empresa, celulares e
  alertas, períodos inválidos e acesso só de RH/admin. Os testes 20 a 50 continuam passando com a 08.
- **Navegador:** Chrome headless com câmera falsa exibindo um QR emitido pelo banco.
  São 22 verificações em `testes/navegador/teste_navegador.py`, cobrindo login, leitura do QR
  pelo jsQR, visitante, saída, histórico, CSV, operadores e Edge Function rodando em Deno.
  Mais 18 em `testes/navegador/teste_presenca.py`, com o **PC 3 h adiantado e no fuso de Tóquio**:
  terminal, relógio do servidor, QR fora do horário, liberação, documento conferido, bolinhas,
  alertas, configuração, feriados, ausências e filtro de data do histórico.
  Painel e ficha: 25 verificações no Chrome headless (menu por perfil, períodos, gráficos, CSV,
  ficha pelo ranking, pela lista e pela Presença, calendário, mês anterior, porteiro barrado).
  Nenhum erro no console, inclusive de CSP.
- **Limite:** o PostgREST e o Auth foram **simulados** por `testes/navegador/servidor-teste.mjs`.
  As funções SQL, o RLS e os papéis são os reais, mas **ainda não foi testado no Supabase real**.
  O **Realtime** (alertas chegando na hora) não é simulado: no teste, os alertas aparecem ao recarregar.

## Pendências conhecidas

- **QR para visitante:** não existe. O visitante entra por registro manual. Se quiserem,
  é uma extensão do banco (token com validade na data e hora da visita).
- Tentativas de QR negadas por QR inválido/expirado aparecem na tela, mas não ficam gravadas
  (as negadas por **horário** ficam gravadas em `presencas`).
- **Câmera ao vivo no computador do porteiro** (ver o rosto e o documento): próxima etapa (WebRTC).
- **Justificativas** pelo app e **ajuste do horário pelo RH** (marcação original preservada): próxima etapa.
- O operador não troca a própria senha pela tela. Hoje o admin define a senha inicial.
- A lista "Dentro agora" atualiza a cada 30 s e após cada registro. Os **alertas** usam Realtime:
  no Supabase, confira em Database → Publications se a tabela `alertas` está em `supabase_realtime`
  (a migration 07 tenta adicionar sozinha).
- Backup: o plano gratuito do Supabase não tem backup restaurável. É preciso agendar um `pg_dump`.
- Política de retenção LGPD dos visitantes: definir o prazo com a empresa.
