-- Testes da migration 07 (presença, terminal, limite de horário, alertas, bolinhas).
-- Rodar num banco recém-criado: 00_stub → migrations 01..07 → 10_seed → este arquivo.
-- O horário de entrada é configurado RELATIVO à hora atual, então os testes valem
-- em qualquer horário (exceto entre 00:00 e 01:00, quando "agora - 30 min" cai no dia anterior).
\set ON_ERROR_STOP 1
\set QUIET 1
create or replace function pg_temp.espera_erro(sql text, trecho text) returns void language plpgsql as $f$
begin
  begin
    execute sql;
  exception when others then
    if sqlerrm ilike '%' || trecho || '%' then
      raise notice 'OK  erro esperado: %', sqlerrm; return;
    end if;
    raise exception 'FALHOU: esperava "%", veio "%"', trecho, sqlerrm;
  end;
  raise exception 'FALHOU: esperava erro "%", mas executou', trecho;
end $f$;
grant execute on function pg_temp.espera_erro(text, text) to public;

do $$ begin
  if (now() at time zone 'America/Sao_Paulo')::time < '01:00' then
    raise exception 'Rode estes testes depois da 01:00 (horário de Brasília).';
  end if;
end $$;

-- ===== PREPARAÇÃO (superusuário) =====
-- Terminal, funcionários e celulares cadastrados
insert into auth.users (id, email) values ('00000000-0000-0000-0000-0000000000f1', 'terminal@sacchelli.com.br');
insert into public.usuarios_sistema (id, nome, perfil) values ('00000000-0000-0000-0000-0000000000f1', 'Terminal Portaria', 'terminal');

insert into public.pessoas (id, tipo, nome, matricula) values
  ('30000000-0000-0000-0000-00000000000a', 'funcionario', 'Ana Lima',    'F-A'),
  ('30000000-0000-0000-0000-00000000000b', 'funcionario', 'Bia Rocha',   'F-B'),
  ('30000000-0000-0000-0000-00000000000c', 'funcionario', 'Caio Prado',  'F-C'),
  ('30000000-0000-0000-0000-00000000000d', 'funcionario', 'Dani Alves',  'F-D'),
  ('30000000-0000-0000-0000-00000000000e', 'funcionario', 'Eva Mendes',  'F-E'),
  ('30000000-0000-0000-0000-00000000000f', 'funcionario', 'Fábio Reis',  'F-F'),
  ('30000000-0000-0000-0000-000000000010', 'funcionario', 'Gil Souto',   'F-G');
insert into public.credenciais_passkey (pessoa_id, credential_id, public_key)
select id, 'cred-' || matricula, '\x00'::bytea from public.pessoas where matricula like 'F-%';

create or replace function pg_temp.qr(p_matricula text) returns text language sql as $f$
  select public.emitir_qr_token(p.id, c.id, 60) ->> 'token'
  from public.pessoas p join public.credenciais_passkey c on c.pessoa_id = p.id
  where p.matricula = p_matricula
$f$;
create or replace function pg_temp.pid(p_matricula text) returns uuid language sql as $f$
  select id from public.pessoas where matricula = p_matricula
$f$;
grant execute on function pg_temp.pid(text) to public;

-- Classificação: limites exatos (minutos inteiros)
do $$ begin
  assert public._status_chegada('08:05:59', '08:00', 5, 15) = 'no_horario',  'S1';
  assert public._status_chegada('08:06:00', '08:00', 5, 15) = 'atrasado',    'S2';
  assert public._status_chegada('08:15:59', '08:00', 5, 15) = 'atrasado',    'S3';
  assert public._status_chegada('08:16:00', '08:00', 5, 15) = 'fora_limite', 'S4';
  assert public._status_chegada('06:30:00', '08:00', 5, 15) = 'no_horario',  'S5 antes do horário';
  raise notice 'OK  P0 classificação: 5 min verde, até 15 laranja, 16+ vermelho';
end $$;

-- ===== P1 sem configuração: nada de presença nem bloqueio =====
begin;
set local role authenticated;
set local request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000b';  -- porteiro
do $$ declare r jsonb; begin
  r := public.registrar_entrada('20000000-0000-0000-0000-000000000001');
  assert r->>'presenca' is null, 'P1 ' || r;
  assert not exists (select 1 from public.presencas), 'P1 gravou presença sem configuração';
  perform public.registrar_saida((r->>'movimentacao_id')::uuid);
  raise notice 'OK  P1 sem horário configurado: entrada normal, sem presença';
end $$;
commit;

-- ===== P2 configuração: porteiro não altera, RH altera, validações =====
begin;
set local role authenticated;
set local request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000b';
do $$ declare n int; begin
  update public.config_presenca set hora_entrada = '08:00';
  get diagnostics n = row_count;
  assert n = 0, 'P2 porteiro alterou a configuração';
  assert (select hora_entrada from public.config_presenca) is null, 'P2';
  raise notice 'OK  P2 porteiro não altera a configuração';
end $$;
commit;

begin;
set local role authenticated;
set local request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000c';  -- RH
select from pg_temp.espera_erro($q$update public.config_presenca set tolerancia_min = 20, limite_min = 10$q$, 'cfg_limite_apos_tolerancia');
select from pg_temp.espera_erro($q$update public.config_presenca set dias_semana = '{1,8}'$q$, 'cfg_dias_validos');
select from pg_temp.espera_erro($q$update public.config_presenca set updated_by = null$q$, 'permission denied');
do $$ begin
  update public.config_presenca
     set hora_entrada = ((now() at time zone 'America/Sao_Paulo') - interval '3 minutes')::time,
         dias_semana = '{1,2,3,4,5,6,7}';
  assert (select updated_by from public.config_presenca) = '00000000-0000-0000-0000-00000000000c', 'P2 autor';
  raise notice 'OK  P2 RH configura (horário = agora - 3 min, todos os dias para o teste)';
end $$;
commit;

-- ===== P3 terminal lê QR no horário: verde =====
do $$ begin perform set_config('t.ana', pg_temp.qr('F-A'), false); end $$;
begin;
set local role authenticated;
set local request.jwt.claim.sub = '00000000-0000-0000-0000-0000000000f1';  -- terminal
do $$ declare r jsonb; begin
  assert public.perfil_atual() is null and public.eh_terminal(), 'P3 perfil do terminal';
  r := public.consumir_qr_token(current_setting('t.ana'));
  assert r->>'status' = 'autorizado' and r->>'tipo' = 'entrada' and r->>'presenca' = 'no_horario', 'P3 ' || r;
  assert r->'pessoa'->>'nome' = 'Ana Lima', 'P3 nome';
  raise notice 'OK  P3 terminal leu o QR: entrada no horário (verde)';
end $$;
commit;
do $$ begin
  assert (select status from public.presencas where pessoa_id = pg_temp.pid('F-A')) = 'no_horario', 'P3 presença';
  assert (select movimentacao_id is not null from public.presencas where pessoa_id = pg_temp.pid('F-A')), 'P3 ligação';
  assert (select resultado from public.qr_tokens where pessoa_id = pg_temp.pid('F-A')) = 'entrada', 'P3 resultado do QR';
  assert (select entrada_registrada_por from public.movimentacoes where pessoa_id = pg_temp.pid('F-A'))
         = '00000000-0000-0000-0000-0000000000f1', 'P3 autor = terminal';
end $$;

-- ===== P4/P5 saída pelo QR e reentrada no mesmo dia =====
do $$ begin perform set_config('t.ana', pg_temp.qr('F-A'), false); end $$;
begin;
set local role authenticated;
set local request.jwt.claim.sub = '00000000-0000-0000-0000-0000000000f1';
do $$ declare r jsonb; begin
  r := public.consumir_qr_token(current_setting('t.ana'));
  assert r->>'status' = 'autorizado' and r->>'tipo' = 'saida', 'P4 ' || r;
  raise notice 'OK  P4 segunda leitura = saída';
end $$;
commit;

-- Depois do limite: hora = agora - 30 min (reentrada da Ana continua liberada)
begin;
set local role authenticated;
set local request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000c';
update public.config_presenca set hora_entrada = ((now() at time zone 'America/Sao_Paulo') - interval '10 minutes')::time;
commit;

do $$ begin perform set_config('t.ana', pg_temp.qr('F-A'), false); end $$;
do $$ begin perform set_config('t.bia', pg_temp.qr('F-B'), false); end $$;
begin;
set local role authenticated;
set local request.jwt.claim.sub = '00000000-0000-0000-0000-0000000000f1';
do $$ declare r jsonb; begin
  r := public.consumir_qr_token(current_setting('t.ana'));
  assert r->>'tipo' = 'entrada' and r->>'presenca' is null, 'P5 ' || r;

  -- ===== P6 Bia chega 10 min depois: laranja =====
  r := public.consumir_qr_token(current_setting('t.bia'));
  assert r->>'status' = 'autorizado' and r->>'presenca' = 'atrasado', 'P6 ' || r;
  raise notice 'OK  P6 chegada com 10 min: atrasado (laranja), entrada liberada';
end $$;
commit;
do $$ begin
  assert (select count(*) from public.presencas where pessoa_id = pg_temp.pid('F-A')) = 1, 'P5 duplicou presença';
  assert (select status from public.presencas where pessoa_id = pg_temp.pid('F-A')) = 'no_horario', 'P5 mudou a cor';
  assert (select count(*) from public.movimentacoes where pessoa_id = pg_temp.pid('F-A')) = 2, 'P5 movimentações';
  raise notice 'OK  P5 reentrada no mesmo dia não muda a presença';
end $$;

-- ===== P7 Caio chega 30 min depois: bloqueado, RH avisado =====
begin;
set local role authenticated;
set local request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000c';
update public.config_presenca set hora_entrada = ((now() at time zone 'America/Sao_Paulo') - interval '30 minutes')::time;
commit;

do $$ begin perform set_config('t.caio', pg_temp.qr('F-C'), false); end $$;
begin;
set local role authenticated;
set local request.jwt.claim.sub = '00000000-0000-0000-0000-0000000000f1';
do $$ declare r jsonb; begin
  r := public.consumir_qr_token(current_setting('t.caio'));
  assert r->>'status' = 'fora_do_horario', 'P7 ' || r;
  assert r->'pessoa'->>'nome' = 'Caio Prado', 'P7 nome';
  r := public.consumir_qr_token(current_setting('t.caio'));
  assert r->>'status' = 'ja_usado', 'P7 QR não foi queimado: ' || r;
  raise notice 'OK  P7 30 min depois: entrada negada e QR queimado';
end $$;
commit;
do $$ begin perform set_config('t.caio', pg_temp.qr('F-C'), false); end $$;
begin;
set local role authenticated;
set local request.jwt.claim.sub = '00000000-0000-0000-0000-0000000000f1';
do $$ declare r jsonb; begin
  r := public.consumir_qr_token(current_setting('t.caio'));
  assert r->>'status' = 'fora_do_horario', 'P7b ' || r;
end $$;
commit;
do $$ declare p public.presencas%rowtype; begin
  select * into p from public.presencas where pessoa_id = pg_temp.pid('F-C');
  assert p.status = 'fora_limite' and p.bloqueada and p.liberada_em is null and p.movimentacao_id is null, 'P7 presença';
  assert p.tentativas = 2, 'P7 tentativas ' || p.tentativas;
  assert (select count(*) from public.alertas where pessoa_id = p.pessoa_id and tipo = 'fora_do_horario') = 1, 'P7 alerta duplicado';
  assert not exists (select 1 from public.movimentacoes where pessoa_id = p.pessoa_id), 'P7 entrou';
  assert (select resultado from public.qr_tokens where pessoa_id = p.pessoa_id order by emitido_em desc limit 1) = 'fora_do_horario', 'P7 resultado';
  raise notice 'OK  P7 nova tentativa: continua bloqueado, conta tentativas, 1 alerta só';
end $$;

-- ===== P8/P9/P10 porteiro: manual barrado, liberação com motivo =====
begin;
set local role authenticated;
set local request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000b';
select from pg_temp.espera_erro(format('select public.registrar_entrada(%L)', pg_temp.pid('F-C')), 'Liberar entrada');
select from pg_temp.espera_erro(format('select public.liberar_entrada_funcionario(%L, %L)', pg_temp.pid('F-C'), ' ok '), 'motivo');
select from pg_temp.espera_erro(format('select public.liberar_entrada_funcionario(%L, %L)', pg_temp.pid('F-C'), repeat('x', 301)), 'muito longo');
select from pg_temp.espera_erro(format('select public.liberar_entrada_funcionario(%L, %L)', pg_temp.pid('F-B'), 'Motivo qualquer'), 'já está dentro');
do $$ declare r jsonb; p public.presencas%rowtype; begin
  r := public.liberar_entrada_funcionario(pg_temp.pid('F-C'), 'Ônibus quebrou, RH autorizou por telefone');
  assert r->>'tipo' = 'entrada' and (r->>'liberada')::boolean, 'P9 ' || r;
  select * into p from public.presencas where pessoa_id = pg_temp.pid('F-C');
  assert p.liberada_em is not null and p.liberada_por = '00000000-0000-0000-0000-00000000000b', 'P9 liberação';
  assert p.status = 'fora_limite' and p.movimentacao_id = (r->>'movimentacao_id')::uuid, 'P9 presença';
  assert (select observacao from public.movimentacoes where id = (r->>'movimentacao_id')::uuid) like 'Entrada liberada fora do horário: Ônibus%', 'P9 obs';
  assert (select count(*) from public.alertas where pessoa_id = p.pessoa_id and tipo = 'liberacao_manual') = 1, 'P9 alerta';
  raise notice 'OK  P8/P9 manual barrado; liberação exige motivo, grava quem liberou e avisa o RH';
end $$;
commit;

-- ===== P11 liberação direta (sem QR antes) registra o atraso =====
begin;
set local role authenticated;
set local request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000b';
do $$ declare r jsonb; begin
  r := public.liberar_entrada_funcionario(pg_temp.pid('F-D'), 'Celular sem bateria, chegou atrasada');
  assert (r->>'liberada')::boolean, 'P11 ' || r;
  assert (select bloqueada and liberada_em is not null and status = 'fora_limite'
          from public.presencas where pessoa_id = pg_temp.pid('F-D')), 'P11 presença';
  assert (select count(*) from public.alertas where pessoa_id = pg_temp.pid('F-D')) = 2, 'P11 alertas';
  raise notice 'OK  P11 liberação direta pelo porteiro: atraso registrado + 2 alertas';
end $$;
commit;

-- ===== P12 o terminal não vê nem faz nada além do QR =====
begin;
set local role authenticated;
set local request.jwt.claim.sub = '00000000-0000-0000-0000-0000000000f1';
select from pg_temp.espera_erro($q$select public.buscar_pessoas('Ana')$q$, 'Acesso negado');
select from pg_temp.espera_erro(format('select public.registrar_entrada(%L)', pg_temp.pid('F-E')), 'Acesso negado');
select from pg_temp.espera_erro(format('select public.liberar_entrada_funcionario(%L, %L)', pg_temp.pid('F-E'), 'Motivo qualquer'), 'Acesso negado');
select from pg_temp.espera_erro($q$select * from public.espelho_semana()$q$, 'restrito');
select from pg_temp.espera_erro($q$select public.listar_funcionarios()$q$, 'restrito');
select from pg_temp.espera_erro($q$select public.registrar_passagem('20000000-0000-0000-0000-000000000001')$q$, 'permission denied');
do $$ declare r jsonb; begin
  assert (select count(*) from public.pessoas) = 0, 'P12 vê pessoas';
  assert (select count(*) from public.movimentacoes) = 0, 'P12 vê movimentações';
  assert (select count(*) from public.vw_movimentacoes) = 0, 'P12 vê histórico';
  assert (select count(*) from public.presencas) = 0, 'P12 vê presenças';
  assert (select count(*) from public.alertas) = 0, 'P12 vê alertas';
  assert (select count(*) from public.setores) = 0, 'P12 vê setores';
  assert (select count(*) from public.usuarios_sistema) = 1, 'P12 vê só o próprio usuário';
  r := public.resumo_portaria();
  assert (r->>'dentro_agora')::int = 0, 'P12 resumo';
  r := public.agora_servidor();
  assert r ? 'agora' and r ? 'hoje', 'P12 agora_servidor';
  raise notice 'OK  P12 terminal: só QR e hora do servidor; não vê pessoas, histórico, presenças nem alertas';
end $$;
commit;

-- ===== P13/P14 presença imutável e funções internas fechadas =====
begin;
set local role authenticated;
set local request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000a';  -- admin
select from pg_temp.espera_erro($q$update public.presencas set status = 'no_horario'$q$, 'permission denied');
select from pg_temp.espera_erro($q$delete from public.presencas$q$, 'permission denied');
select from pg_temp.espera_erro($q$insert into public.presencas (pessoa_id, data, hora_prevista, tolerancia_min, limite_min, status) values ('30000000-0000-0000-0000-00000000000e', current_date, '08:00', 5, 15, 'no_horario')$q$, 'permission denied');
select from pg_temp.espera_erro($q$insert into public.movimentacoes (pessoa_id, metodo_entrada) values ('30000000-0000-0000-0000-00000000000e', 'manual')$q$, 'permission denied');
select from pg_temp.espera_erro($q$select public._avaliar_chegada('30000000-0000-0000-0000-00000000000e')$q$, 'permission denied');
select from pg_temp.espera_erro($q$select public._registrar_bloqueio('30000000-0000-0000-0000-00000000000e')$q$, 'permission denied');
select from pg_temp.espera_erro($q$select public._criar_alerta('fora_do_horario', null, null, 'x')$q$, 'permission denied');
select from pg_temp.espera_erro($q$update public.alertas set lido_em = now()$q$, 'permission denied');
commit;
select from pg_temp.espera_erro($q$update public.presencas set status = 'no_horario' where status = 'fora_limite'$q$, 'não pode ser alterado');
select from pg_temp.espera_erro($q$delete from public.presencas$q$, 'não pode ser apagada');
do $$ begin raise notice 'OK  P13/P14 presença imutável (nem o admin, nem o superusuário) e funções internas fechadas'; end $$;

-- ===== P15 documento com foto conferido =====
begin;
set local role authenticated;
set local request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000b';
select from pg_temp.espera_erro($q$select public.registrar_entrada_externo('visitante','Paulo Neto','cpf','111.444.777-35')$q$, 'documento com foto');
select from pg_temp.espera_erro($q$select public.registrar_entrada_externo('visitante','Paulo Neto','cpf','111.444.777-35', p_documento_conferido => false)$q$, 'documento com foto');
do $$ declare r jsonb; v uuid; begin
  r := public.registrar_entrada_externo('visitante','Paulo Neto','cpf','111.444.777-35', p_documento_conferido => true);
  v := (r->>'pessoa_id')::uuid;
  assert (select documento_conferido from public.vw_movimentacoes where movimentacao_id = (r->>'movimentacao_id')::uuid), 'P15 coluna';
  perform public.registrar_saida((r->>'movimentacao_id')::uuid);
  perform pg_temp.espera_erro(format('select public.registrar_entrada(%L)', v), 'documento com foto');
  r := public.registrar_entrada(v, p_documento_conferido => true);
  assert r->>'tipo' = 'entrada', 'P15 recorrente';
  raise notice 'OK  P15 externo só entra com documento com foto conferido (novo e recorrente)';
end $$;
commit;

-- ===== P16 feriado e ausência: sem bloqueio nem presença =====
insert into public.feriados (data, descricao) values ((now() at time zone 'America/Sao_Paulo')::date, 'Feriado de teste');
do $$ begin perform set_config('t.fabio', pg_temp.qr('F-F'), false); end $$;
begin;
set local role authenticated;
set local request.jwt.claim.sub = '00000000-0000-0000-0000-0000000000f1';
do $$ declare r jsonb; begin
  r := public.consumir_qr_token(current_setting('t.fabio'));
  assert r->>'status' = 'autorizado' and r->>'presenca' is null, 'P16 ' || r;
  raise notice 'OK  P16 feriado: entra a qualquer hora, sem presença';
end $$;
commit;
delete from public.feriados;

begin;
set local role authenticated;
set local request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000b';
select from pg_temp.espera_erro(format('insert into public.ausencias (pessoa_id, tipo, inicio, fim) values (%L, %L, current_date, current_date)', pg_temp.pid('F-E'), 'ferias'), 'row-level security');
select from pg_temp.espera_erro($q$insert into public.feriados (data, descricao) values (current_date + 100, 'Teste')$q$, 'row-level security');
commit;

begin;
set local role authenticated;
set local request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000c';
select from pg_temp.espera_erro(format('insert into public.ausencias (pessoa_id, tipo, inicio, fim) values (%L, %L, current_date, current_date)',
  (select id from public.pessoas where tipo = 'visitante' limit 1), 'folga'), 'só pode ser lançada para funcionário');
select from pg_temp.espera_erro(format('insert into public.ausencias (pessoa_id, tipo, inicio, fim) values (%L, %L, current_date, current_date - 1)', pg_temp.pid('F-E'), 'folga'), 'ausencia_periodo');
do $$ begin
  insert into public.ausencias (pessoa_id, tipo, inicio, fim)
  values (pg_temp.pid('F-G'), 'ferias', (now() at time zone 'America/Sao_Paulo')::date, (now() at time zone 'America/Sao_Paulo')::date + 10);
  insert into public.feriados (data, descricao)
  values ((now() at time zone 'America/Sao_Paulo')::date + 7, 'Feriado da semana que vem');
  assert (select criado_por from public.ausencias) = '00000000-0000-0000-0000-00000000000c', 'P16 autor';
  raise notice 'OK  P16 porteiro não lança ausência/feriado; RH lança (só para funcionário, período válido)';
end $$;
commit;

-- Gil está de férias: chega depois do limite e entra, sem presença
do $$ begin perform set_config('t.gil', pg_temp.qr('F-G'), false); end $$;
begin;
set local role authenticated;
set local request.jwt.claim.sub = '00000000-0000-0000-0000-0000000000f1';
do $$ declare r jsonb; begin
  r := public.consumir_qr_token(current_setting('t.gil'));
  assert r->>'status' = 'autorizado' and r->>'presenca' is null, 'P16 férias ' || r;
end $$;
commit;

-- ===== P17 bolinhas da semana =====
begin;
set local role authenticated;
set local request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000b';
select from pg_temp.espera_erro($q$select * from public.espelho_semana()$q$, 'restrito');
commit;

begin;
set local role authenticated;
set local request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000c';
do $$
declare
  v_hoje date := (now() at time zone 'America/Sao_Paulo')::date;
  st text;
  n int;
begin
  create temp table pg_temp.esp on commit drop as select * from public.espelho_semana();
  select count(*) into n from pg_temp.esp;
  assert n = 8, 'P17 funcionários ativos: ' || n;
  assert (select bool_and(jsonb_array_length(dias) = 7) from pg_temp.esp), 'P17 7 dias (config de teste)';

  select d->>'status' into st from pg_temp.esp e, jsonb_array_elements(e.dias) d where e.matricula = 'F-A' and (d->>'data')::date = v_hoje;
  assert st = 'no_horario', 'P17 Ana ' || st;
  select d->>'status' into st from pg_temp.esp e, jsonb_array_elements(e.dias) d where e.matricula = 'F-B' and (d->>'data')::date = v_hoje;
  assert st = 'atrasado', 'P17 Bia ' || st;
  select d->>'status' || '/' || (d->>'liberada') into st from pg_temp.esp e, jsonb_array_elements(e.dias) d where e.matricula = 'F-C' and (d->>'data')::date = v_hoje;
  assert st = 'fora_limite/true', 'P17 Caio ' || st;
  select d->>'status' into st from pg_temp.esp e, jsonb_array_elements(e.dias) d where e.matricula = 'F-E' and (d->>'data')::date = v_hoje;
  assert st = 'falta', 'P17 Eva (não veio, passou do limite) ' || st;
  select d->>'status' into st from pg_temp.esp e, jsonb_array_elements(e.dias) d where e.matricula = 'F-G' and (d->>'data')::date = v_hoje;
  assert st = 'ferias', 'P17 Gil ' || st;
  -- dias anteriores ao cadastro (todos foram criados hoje)
  select count(*) into n from pg_temp.esp e, jsonb_array_elements(e.dias) d
   where (d->>'data')::date < v_hoje and d->>'status' <> 'sem_cadastro';
  assert n = 0, 'P17 dias antes do cadastro';
  -- dias futuros
  select count(*) into n from pg_temp.esp e, jsonb_array_elements(e.dias) d
   where (d->>'data')::date > v_hoje and d->>'status' not in ('futuro', 'ferias');
  assert n = 0, 'P17 futuro';

  -- semana que vem: feriado + férias do Gil
  select d->>'status' into st from public.espelho_semana(v_hoje + 7) e, jsonb_array_elements(e.dias) d
   where e.matricula = 'F-A' and (d->>'data')::date = v_hoje + 7;
  assert st = 'feriado', 'P17 feriado ' || st;
  select d->>'status' into st from public.espelho_semana(v_hoje + 7) e, jsonb_array_elements(e.dias) d
   where e.matricula = 'F-G' and (d->>'data')::date = v_hoje + 8;
  assert st = 'ferias', 'P17 férias ' || st;

  -- filtros
  assert (select count(*) from public.espelho_semana(null, null, 'bia')) = 1, 'P17 busca por nome';
  assert (select count(*) from public.espelho_semana(null, null, 'F-C')) = 1, 'P17 busca por matrícula';
  assert (select count(*) from public.espelho_semana(null, '10000000-0000-0000-0000-000000000001')) = 1, 'P17 filtro setor';
  raise notice 'OK  P17 bolinhas: verde, laranja, vermelho (liberado), falta, férias, feriado, futuro, antes do cadastro, filtros';
end $$;
commit;

-- ===== P18 alertas e resumo =====
begin;
set local role authenticated;
set local request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000b';
select from pg_temp.espera_erro($q$select public.marcar_alertas_lidos(array(select id from public.alertas))$q$, 'restrito');
do $$ declare r jsonb; begin
  assert (select count(*) from public.alertas) = 4, 'P18 porteiro vê alertas: ' || (select count(*) from public.alertas);
  r := public.resumo_portaria();
  assert (r->>'atrasados_hoje')::int = 3 and (r->>'bloqueados_hoje')::int = 0, 'P18 resumo ' || r;
end $$;
commit;
begin;
set local role authenticated;
set local request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000c';
do $$ begin
  assert public.marcar_alertas_lidos(array(select id from public.alertas)) = 4, 'P18 marcar';
  assert public.marcar_alertas_lidos(array(select id from public.alertas)) = 0, 'P18 marcar de novo';
  assert (select bool_and(lido_por = '00000000-0000-0000-0000-00000000000c') from public.alertas), 'P18 lido_por';
  raise notice 'OK  P18 alertas: porteiro vê, RH marca como lidos; resumo com atrasados e bloqueados';
end $$;
commit;

-- ===== P19 sem bloqueio configurado: entra, mas fica vermelho =====
begin;
set local role authenticated;
set local request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000a';
update public.config_presenca set bloquear_fora_limite = false;
commit;
do $$ begin perform set_config('t.eva', pg_temp.qr('F-E'), false); end $$;
begin;
set local role authenticated;
set local request.jwt.claim.sub = '00000000-0000-0000-0000-0000000000f1';
do $$ declare r jsonb; begin
  r := public.consumir_qr_token(current_setting('t.eva'));
  assert r->>'status' = 'autorizado' and r->>'presenca' = 'fora_limite', 'P19 ' || r;
  raise notice 'OK  P19 bloqueio desligado: entra e fica registrado como fora do limite';
end $$;
commit;
begin;
set local role authenticated;
set local request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000b';
do $$ begin
  perform public.registrar_saida((select id from public.movimentacoes where pessoa_id = pg_temp.pid('F-E') and saida_em is null));
  perform pg_temp.espera_erro(format('select public.liberar_entrada_funcionario(%L, %L)', pg_temp.pid('F-E'), 'Motivo qualquer'), 'não está bloqueada');
  perform pg_temp.espera_erro(format('select public.liberar_entrada_funcionario(%L, %L)',
    (select id from public.pessoas where tipo = 'visitante' limit 1), 'Motivo qualquer'), 'só para funcionários');
  raise notice 'OK  P10 "liberar" só para funcionário bloqueado';
end $$;
commit;

-- ===== P20 funcionário (app) vê só a própria presença e o resultado do QR =====
insert into public.presencas (pessoa_id, data, hora_prevista, tolerancia_min, limite_min, status)
values ('20000000-0000-0000-0000-000000000001', (now() at time zone 'America/Sao_Paulo')::date - 1, '08:00', 5, 15, 'atrasado');
begin;
set local role authenticated;
set local request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000d';  -- João (app)
do $$ begin
  assert (select count(*) from public.presencas) = 1, 'P20 vê presenças de outros';
  assert (select count(*) from public.alertas) = 0, 'P20 vê alertas';
  assert (select count(*) from public.config_presenca) = 0, 'P20 vê configuração';
  perform resultado from public.qr_tokens;
  raise notice 'OK  P20 funcionário vê só a própria presença; sem alertas nem configuração';
end $$;
commit;

-- ===== P21 auditoria =====
do $$ begin
  assert (select count(*) from public.auditoria where tabela = 'config_presenca' and acao = 'UPDATE') >= 4, 'P21 config';
  assert (select count(*) from public.auditoria where tabela = 'presencas') >= 7, 'P21 presenças';
  assert exists (select 1 from public.auditoria where tabela = 'ausencias' and usuario_id = '00000000-0000-0000-0000-00000000000c'), 'P21 ausências';
  raise notice 'OK  P21 auditoria de configuração, presenças e ausências';
end $$;

select 'FIM: testes de presença passaram' as resultado;
