-- Testes da migration 08 (painel gerencial e ficha do funcionário).
-- Rodar num banco recém-criado: 00_stub → migrations 01..08 → 10_seed → este arquivo.
-- Usa a semana de segunda a domingo de DUAS semanas atrás, então vale em qualquer dia e hora.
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

-- d0 = segunda-feira de duas semanas atrás
create or replace function pg_temp.d0() returns date language sql as $f$
  select (date_trunc('week', (now() at time zone 'America/Sao_Paulo')::date) - interval '14 days')::date
$f$;
grant execute on function pg_temp.d0() to public;
-- instante em Brasília: dia d0 + n, às hh:mm
create or replace function pg_temp.em(n int, hm text) returns timestamptz language sql as $f$
  select ((pg_temp.d0() + n)::text || ' ' || hm)::timestamp at time zone 'America/Sao_Paulo'
$f$;

create or replace function pg_temp.op() returns uuid language sql as $f$ select '00000000-0000-0000-0000-00000000000b'::uuid $f$;  -- porteiro

-- ===== PREPARAÇÃO (superusuário; gatilhos desligados para gravar o passado) =====
insert into public.setores (id, nome) values
  ('10000000-0000-0000-0000-000000000003', 'Produção'),
  ('10000000-0000-0000-0000-000000000004', 'Expedição');

set session_replication_role = replica;
insert into public.pessoas (id, tipo, nome, matricula, setor_id, ativo, created_at) values
  ('60000000-0000-0000-0000-00000000000a', 'funcionario', 'Ana Pontual', 'P-A', '10000000-0000-0000-0000-000000000003', true,  pg_temp.em(-30, '09:00')),
  ('60000000-0000-0000-0000-00000000000b', 'funcionario', 'Bruno Atraso', 'P-B', '10000000-0000-0000-0000-000000000004', true, pg_temp.em(-30, '09:00')),
  ('60000000-0000-0000-0000-00000000000c', 'funcionario', 'Carla Inativa', 'P-C', '10000000-0000-0000-0000-000000000003', false, pg_temp.em(-30, '09:00')),
  ('60000000-0000-0000-0000-00000000000d', 'funcionario', 'Davi Novato', 'P-D', '10000000-0000-0000-0000-000000000003', true,  pg_temp.em(3, '07:00'));
insert into public.pessoas (id, tipo, nome, documento_tipo, documento, empresa, created_at) values
  ('60000000-0000-0000-0000-0000000000e1', 'visitante', 'Vera Visita', 'rg', '900111', 'Empresa Modelo', pg_temp.em(-30, '09:00'));

insert into public.credenciais_passkey (pessoa_id, credential_id, public_key, dispositivo, created_at, revogada_em) values
  ('60000000-0000-0000-0000-00000000000b', 'cred-b1', '\x00', 'Celular novo',   pg_temp.em(-10, '09:00'), null),
  ('60000000-0000-0000-0000-00000000000b', 'cred-b0', '\x00', 'Celular antigo', pg_temp.em(-20, '09:00'), pg_temp.em(-10, '08:00'));

-- Ana: seg, ter, qua e sex no horário (qui é feriado)
insert into public.presencas (pessoa_id, data, primeira_leitura_em, hora_prevista, tolerancia_min, limite_min, status)
select '60000000-0000-0000-0000-00000000000a', pg_temp.d0() + n, pg_temp.em(n, '07:58'), '08:00', 5, 15, 'no_horario'
from unnest(array[0, 1, 2, 4]) n;
insert into public.movimentacoes (pessoa_id, entrada_em, saida_em, metodo_entrada, metodo_saida, entrada_registrada_por, saida_registrada_por)
select '60000000-0000-0000-0000-00000000000a', pg_temp.em(n, '07:58'), pg_temp.em(n, '16:58'), 'qr', 'qr', pg_temp.op(), pg_temp.op()
from unnest(array[0, 1, 2, 4]) n;
-- Ana está dentro agora (entrada de hoje)
insert into public.movimentacoes (pessoa_id, entrada_em, metodo_entrada, entrada_registrada_por)
values ('60000000-0000-0000-0000-00000000000a', now() - interval '1 hour', 'qr', pg_temp.op());

-- Bruno: seg atrasado, ter fora do limite (liberado), qua falta, qui feriado, sex férias
insert into public.presencas (pessoa_id, data, primeira_leitura_em, hora_prevista, tolerancia_min, limite_min, status, bloqueada,
                              liberada_em, liberada_por, motivo_liberacao) values
  ('60000000-0000-0000-0000-00000000000b', pg_temp.d0(),     pg_temp.em(0, '08:10'), '08:00', 5, 15, 'atrasado',    false, null, null, null),
  ('60000000-0000-0000-0000-00000000000b', pg_temp.d0() + 1, pg_temp.em(1, '08:30'), '08:00', 5, 15, 'fora_limite', true,
   pg_temp.em(1, '08:34'), '00000000-0000-0000-0000-00000000000b', 'Ônibus quebrou');
insert into public.movimentacoes (pessoa_id, entrada_em, saida_em, metodo_entrada, metodo_saida, entrada_registrada_por, saida_registrada_por) values
  ('60000000-0000-0000-0000-00000000000b', pg_temp.em(0, '08:10'), pg_temp.em(0, '16:10'), 'qr', 'qr', pg_temp.op(), pg_temp.op()),
  ('60000000-0000-0000-0000-00000000000b', pg_temp.em(1, '08:34'), pg_temp.em(1, '16:34'), 'manual', 'qr', pg_temp.op(), pg_temp.op());
insert into public.ausencias (pessoa_id, tipo, inicio, fim) values
  ('60000000-0000-0000-0000-00000000000b', 'ferias', pg_temp.d0() + 4, pg_temp.d0() + 10);
insert into public.alertas (tipo, pessoa_id, mensagem, criado_em) values
  ('fora_do_horario', '60000000-0000-0000-0000-00000000000b', 'Bruno Atraso chegou às 08:30', pg_temp.em(1, '08:30')),
  ('fora_do_horario', '60000000-0000-0000-0000-00000000000b', 'Fora do período', pg_temp.em(-20, '08:30'));

-- Visitante: duas visitas a Compras (10h e 14h, 1 hora cada)
insert into public.movimentacoes (pessoa_id, entrada_em, saida_em, setor_destino_id, metodo_entrada, metodo_saida, documento_conferido, entrada_registrada_por, saida_registrada_por) values
  ('60000000-0000-0000-0000-0000000000e1', pg_temp.em(0, '10:00'), pg_temp.em(0, '11:00'), '10000000-0000-0000-0000-000000000001', 'manual', 'manual', true, pg_temp.op(), pg_temp.op()),
  ('60000000-0000-0000-0000-0000000000e1', pg_temp.em(2, '14:00'), pg_temp.em(2, '15:00'), '10000000-0000-0000-0000-000000000001', 'manual', 'manual', true, pg_temp.op(), pg_temp.op());
set session_replication_role = default;

-- ===== F1 sem horário configurado: dias sem chegada ficam "sem_jornada" =====
begin;
set local role authenticated;
set local request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000c';  -- RH
do $$
declare f jsonb := public.ficha_funcionario('60000000-0000-0000-0000-00000000000b', pg_temp.d0(), pg_temp.d0() + 6);
begin
  assert (f -> 'dias' -> 2 ->> 'status') = 'sem_jornada', 'F1 quarta sem configuração';
  assert (f -> 'dias' -> 0 ->> 'status') = 'atrasado', 'F1 presença gravada mantém a cor';
  assert (f ->> 'configurado')::boolean = false, 'F1 configurado';
  raise notice 'OK  F1 sem horário configurado: sem falta, presença gravada mantém a cor';
end $$;
commit;

update public.config_presenca set hora_entrada = '08:00', tolerancia_min = 5, limite_min = 15, dias_semana = '{1,2,3,4,5}';
insert into public.feriados (data, descricao) values (pg_temp.d0() + 3, 'Feriado de teste');

-- ===== F2 painel do RH: totais, presença e listas =====
begin;
set local role authenticated;
set local request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000c';  -- RH
do $$
declare
  p jsonb := public.painel_gerencial(pg_temp.d0(), pg_temp.d0() + 6);
  t jsonb := p -> 'totais';
  pr jsonb := p -> 'presenca';
begin
  assert (t ->> 'entradas')::int = 8, 'F2 entradas: ' || (t ->> 'entradas');
  assert (t ->> 'entradas_funcionarios')::int = 6, 'F2 entradas funcionários';
  assert (t ->> 'entradas_externos')::int = 2, 'F2 entradas externos';
  assert (t ->> 'pessoas_distintas')::int = 3, 'F2 pessoas distintas';
  assert (t ->> 'externos_distintos')::int = 1, 'F2 externos distintos';
  assert (t ->> 'permanencia_media_min')::int = 405, 'F2 permanência média: ' || (t ->> 'permanencia_media_min');
  assert (t ->> 'alertas')::int = 1, 'F2 alertas do período';
  assert (t ->> 'dentro_agora')::int = 1, 'F2 dentro agora';
  raise notice 'OK  F2 totais: 8 entradas (6 de funcionários, 2 de externos), permanência média 405 min';

  assert (pr ->> 'no_horario')::int = 4,  'F2 no horário: ' || pr::text;
  assert (pr ->> 'atrasado')::int = 1,    'F2 atrasado';
  assert (pr ->> 'fora_limite')::int = 1, 'F2 fora do limite';
  assert (pr ->> 'falta')::int = 2,       'F2 faltas: Bruno na quarta e Davi na sexta';
  assert (pr ->> 'liberadas')::int = 1,   'F2 liberadas';
  assert (pr ->> 'ausencias')::int = 1,   'F2 ausências';
  assert (pr ->> 'pontualidade')::numeric = 50.0, 'F2 pontualidade: ' || (pr ->> 'pontualidade');
  raise notice 'OK  F2 presença: inativa fora, dias antes do cadastro não contam, feriado e férias não contam; 50%% pontual';

  assert jsonb_array_length(p -> 'por_dia') = 7, 'F2 por dia';
  assert (p -> 'por_dia' -> 0 ->> 'no_horario')::int = 1 and (p -> 'por_dia' -> 0 ->> 'atrasado')::int = 1, 'F2 segunda';
  assert (p -> 'por_dia' -> 0 ->> 'entradas_externos')::int = 1, 'F2 segunda externos';
  assert (p -> 'por_dia' -> 2 ->> 'falta')::int = 1, 'F2 quarta falta';
  assert (p -> 'por_dia' -> 3 ->> 'expediente')::boolean = false, 'F2 feriado sem expediente';
  assert (p -> 'por_dia' -> 5 ->> 'expediente')::boolean = false, 'F2 sábado sem expediente';
  assert (select sum((x ->> 'entradas')::int) from jsonb_array_elements(p -> 'por_hora') x) = 8, 'F2 por hora soma';
  assert (p -> 'por_hora' -> 7 ->> 'entradas')::int = 4 and (p -> 'por_hora' -> 8 ->> 'entradas')::int = 2, 'F2 horas 7 e 8';
  assert (p -> 'por_hora' -> 10 ->> 'entradas')::int = 1, 'F2 hora 10';
  assert (p -> 'visitas_por_setor' -> 0 ->> 'setor') = 'Compras'
     and (p -> 'visitas_por_setor' -> 0 ->> 'entradas')::int = 2, 'F2 visitas por setor';
  assert (select count(*) from jsonb_array_elements(p -> 'por_tipo')) = 2, 'F2 por tipo';
  raise notice 'OK  F2 gráficos: por dia, por hora (Brasília), por tipo e visitas por setor';

  assert jsonb_array_length(p -> 'ranking') = 2, 'F2 ranking só quem atrasou ou faltou';
  assert (p -> 'ranking' -> 0 ->> 'nome') = 'Bruno Atraso', 'F2 ranking nome';
  assert (p -> 'ranking' -> 0 ->> 'falta')::int = 1 and (p -> 'ranking' -> 0 ->> 'fora_limite')::int = 1, 'F2 ranking contas';
  assert (p -> 'ranking' -> 1 ->> 'nome') = 'Davi Novato', 'F2 ranking segundo';
  assert exists (select 1 from jsonb_array_elements(p -> 'por_setor') s
                 where s ->> 'setor' = 'Produção' and (s ->> 'pontualidade')::numeric = 80
                   and (s ->> 'funcionarios')::int = 2), 'F2 setor Produção';
  assert exists (select 1 from jsonb_array_elements(p -> 'por_setor') s
                 where s ->> 'setor' = 'Expedição' and (s ->> 'pontualidade')::numeric = 0), 'F2 setor Expedição';
  raise notice 'OK  F2 ranking (só quem teve atraso ou falta) e pontualidade por setor';
end $$;
commit;

-- ===== F3 ficha do funcionário =====
begin;
set local role authenticated;
set local request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000c';  -- RH
do $$
declare
  f jsonb := public.ficha_funcionario('60000000-0000-0000-0000-00000000000b', pg_temp.d0(), pg_temp.d0() + 6);
  r jsonb := f -> 'resumo';
begin
  assert (f -> 'pessoa' ->> 'nome') = 'Bruno Atraso' and (f -> 'pessoa' ->> 'setor') = 'Expedição', 'F3 pessoa';
  assert not (f -> 'pessoa') ? 'documento', 'F3 documento completo exposto';
  assert jsonb_array_length(f -> 'dias') = 7, 'F3 dias';
  assert (f -> 'dias' -> 1 ->> 'liberada')::boolean and (f -> 'dias' -> 1 ->> 'motivo_liberacao') = 'Ônibus quebrou', 'F3 liberação';
  assert (f -> 'dias' -> 2 ->> 'status') = 'falta',   'F3 falta';
  assert (f -> 'dias' -> 3 ->> 'status') = 'feriado', 'F3 feriado antes da ausência';
  assert (f -> 'dias' -> 4 ->> 'status') = 'ferias',  'F3 férias';
  assert (f -> 'dias' -> 5 ->> 'status') = 'fim_de_semana', 'F3 sábado';
  assert (r ->> 'pontualidade')::numeric = 0, 'F3 pontualidade';
  assert (r ->> 'chegada_media') = '08:20', 'F3 chegada média: ' || (r ->> 'chegada_media');
  assert (r ->> 'minutos_total')::int = 960 and (r ->> 'media_dia_min')::int = 480, 'F3 tempo na empresa';
  assert (r ->> 'dias_com_entrada')::int = 2, 'F3 dias com entrada';
  assert jsonb_array_length(f -> 'movimentacoes') = 2, 'F3 movimentações';
  assert (f -> 'movimentacoes' -> 0 ->> 'metodo_entrada') = 'manual', 'F3 mais recente primeiro';
  assert jsonb_array_length(f -> 'alertas') = 1, 'F3 só alertas do período';
  assert jsonb_array_length(f -> 'aparelhos') = 2 and (f -> 'aparelhos' -> 0 ->> 'revogado_em') is null, 'F3 aparelhos ativos primeiro';
  assert f -> 'dentro' = 'null'::jsonb or f -> 'dentro' is null, 'F3 Bruno não está dentro';
  raise notice 'OK  F3 ficha: dias, liberação com motivo, feriado antes de férias, tempo na empresa, celulares e alertas';

  f := public.ficha_funcionario('60000000-0000-0000-0000-00000000000a', pg_temp.d0(), pg_temp.d0() + 6);
  assert (f -> 'dentro' ->> 'entrada_em') is not null, 'F3 Ana dentro agora';
  assert (f -> 'resumo' ->> 'pontualidade')::numeric = 100, 'F3 Ana 100%';

  f := public.ficha_funcionario('60000000-0000-0000-0000-00000000000d', pg_temp.d0(), pg_temp.d0() + 6);
  assert (f -> 'dias' -> 0 ->> 'status') = 'sem_cadastro' and (f -> 'dias' -> 4 ->> 'status') = 'falta', 'F3 antes do cadastro';

  f := public.ficha_funcionario('60000000-0000-0000-0000-00000000000c', pg_temp.d0(), pg_temp.d0() + 6);
  assert (f -> 'pessoa' ->> 'ativo')::boolean = false, 'F3 ficha de inativo abre';

  f := public.ficha_funcionario('60000000-0000-0000-0000-00000000000a',
         (now() at time zone 'America/Sao_Paulo')::date + 1, (now() at time zone 'America/Sao_Paulo')::date + 1);
  assert (f -> 'dias' -> 0 ->> 'status') in ('futuro', 'fim_de_semana', 'feriado'), 'F3 amanhã';
  raise notice 'OK  F3 dentro agora, antes do cadastro, funcionário inativo e dia futuro';
end $$;
commit;

-- ===== F4 períodos inválidos e pessoa que não é funcionário =====
begin;
set local role authenticated;
set local request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000a';  -- admin
do $$ begin
  assert public.painel_gerencial(pg_temp.d0(), pg_temp.d0()) ? 'totais', 'F4 admin abre o painel';
  perform pg_temp.espera_erro(format('select public.painel_gerencial(%L, %L)', pg_temp.d0() + 1, pg_temp.d0()), 'Período inválido');
  perform pg_temp.espera_erro(format('select public.painel_gerencial(%L, %L)', pg_temp.d0() - 100, pg_temp.d0()), 'muito longo');
  perform pg_temp.espera_erro('select public.painel_gerencial(null, null)', 'Período inválido');
  perform pg_temp.espera_erro(format('select public.ficha_funcionario(%L, %L, %L)',
    '60000000-0000-0000-0000-0000000000e1', pg_temp.d0(), pg_temp.d0()), 'não encontrado');
  raise notice 'OK  F4 período inválido ou longo recusado; ficha só de funcionário';
end $$;
commit;

-- ===== F5 só RH e admin =====
begin;
set local role authenticated;
set local request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000b';  -- porteiro
do $$ begin
  perform pg_temp.espera_erro(format('select public.painel_gerencial(%L, %L)', pg_temp.d0(), pg_temp.d0()), 'Acesso restrito');
  perform pg_temp.espera_erro(format('select public.ficha_funcionario(%L, %L, %L)',
    '60000000-0000-0000-0000-00000000000a', pg_temp.d0(), pg_temp.d0()), 'Acesso restrito');
  perform pg_temp.espera_erro(format('select * from public._dias_presenca(%L, %L)', pg_temp.d0(), pg_temp.d0()), 'permission denied');
  perform pg_temp.espera_erro(format('select public._conferir_periodo_rh(%L, %L)', pg_temp.d0(), pg_temp.d0()), 'permission denied');
end $$;
commit;

begin;
set local role authenticated;
set local request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000d';  -- funcionário (app)
do $$ begin
  perform pg_temp.espera_erro(format('select public.ficha_funcionario(%L, %L, %L)',
    '20000000-0000-0000-0000-000000000001', pg_temp.d0(), pg_temp.d0()), 'Acesso restrito');
end $$;
commit;

begin;
set local role authenticated;
set local request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000e';  -- operador inativo
do $$ begin
  perform pg_temp.espera_erro(format('select public.painel_gerencial(%L, %L)', pg_temp.d0(), pg_temp.d0()), 'Acesso restrito');
end $$;
commit;

begin;
set local role anon;
do $$ begin
  perform pg_temp.espera_erro(format('select public.painel_gerencial(%L, %L)', pg_temp.d0(), pg_temp.d0()), 'permission denied');
  raise notice 'OK  F5 porteiro, funcionário, operador inativo e anônimo barrados; funções internas fechadas';
end $$;
commit;

-- ===== F6 só leitura: nada foi gravado na auditoria pelas consultas =====
do $$ begin
  assert not exists (select 1 from public.auditoria where tabela in ('presencas', 'movimentacoes')
                     and acao <> 'INSERT' and ocorrido_em > now() - interval '1 minute'), 'F6 alteração inesperada';
  raise notice 'OK  F6 painel e ficha não alteram dados';
end $$;

select 'FIM: testes do painel e da ficha passaram' as resultado;
