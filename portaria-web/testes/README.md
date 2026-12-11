# Testes

## Banco (`banco/`)
PostgreSQL 16 local, imitando o Supabase:

```bash
createdb safeaccess
psql -d safeaccess -f banco/00_stub_supabase.sql      # papéis e auth.uid() como no Supabase
psql -d safeaccess -f <01_schema_inicial.sql>
psql -d safeaccess -f <02_login_funcionario_qr.sql>
psql -d safeaccess -f ../supabase/migrations/20261117000000_portaria_web.sql
psql -d safeaccess -f banco/10_seed.sql
psql -d safeaccess -f banco/20_testes.sql             # termina com "FIM: todos os testes passaram"
```
Para as migrations 04 a 07, rode todas as migrations em ordem e depois, cada um num banco recém-criado
(com o `10_seed.sql`): `30_testes_funcionarios.sql`, `40_testes_passkey.sql`, `50_testes_presenca.sql`
(configura o horário de entrada relativo à hora atual; não rode entre 00:00 e 01:00) e
`60_testes_ficha.sql` (ficha do funcionário; usa a semana de duas semanas atrás, vale em qualquer horário).
Rode `20_testes.sql` sobre um banco recém-criado, porque ele grava dados.

## Navegador (`navegador/`)
Roteiro usado para testar as telas no Chrome headless.

- `servidor-teste.mjs` (uso: `node servidor-teste.mjs ../../web`) serve o front e **imita** o PostgREST e o Auth sobre o PostgreSQL local,
  com RLS e papéis reais.
- `gerar-y4m.mjs` transforma um token de QR num vídeo para a câmera falsa do Chrome.
- `teste_navegador.py` é o roteiro com Playwright (22 verificações).
- `teste_presenca.py` testa as telas da migration 07 (18 verificações) com o relógio do navegador
  3 h adiantado e o fuso de Tóquio: as telas precisam mostrar a hora do servidor em Brasília.
  Prepara o próprio banco (precisa do banco recém-criado com `10_seed.sql`).

Dependências: `npm i pg jsonwebtoken qrcode`, `pip install playwright` e Deno para a Edge Function.
O servidor espera o PostgreSQL em `/tmp:5433`, o banco `safeaccess` e a Edge Function em `:8000`.
Ajuste esses valores no início do arquivo.
