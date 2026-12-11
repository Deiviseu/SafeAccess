-- =====================================================================
-- SafeAccess Sacchelli · 08: Painel gerencial e ficha do funcionário
--
-- Só LEITURA: nenhuma tabela nova e nenhum dado alterado.
--   painel_gerencial(inicio, fim)               → indicadores do período (RH/admin)
--   ficha_funcionario(pessoa_id, inicio, fim)    → tudo de um funcionário (RH/admin)
--   _dias_presenca(inicio, fim, pessoa_id)       → situação de cada dia (interna)
--
-- As regras de cor são as mesmas da tela Presença (espelho_semana, migration 07),
-- com a hora do servidor em Brasília. Período máximo: 93 dias.
-- Pode ser rodada de novo sem apagar nada.
-- =====================================================================


-- =====================================================================
-- 1. SITUAÇÃO DE CADA DIA (interna, mesma lógica do espelho_semana)
--    Um funcionário (p_pessoa_id) ou todos os ativos (p_pessoa_id null).
--    Inclui todos os dias do calendário: os sem expediente aparecem como
--    fim_de_semana, feriado ou o tipo da ausência.
-- =====================================================================
create or replace function public._dias_presenca(
  p_inicio    date,
  p_fim       date,
  p_pessoa_id uuid default null
)
returns table (
  pessoa_id        uuid,
  data             date,
  status           text,
  chegada_em       timestamptz,
  prevista         text,
  bloqueada        boolean,
  liberada         boolean,
  motivo_liberacao text
)
language sql
stable
security definer
set search_path = ''
as $$
  with cfg as (
    select hora_entrada, limite_min from public.config_presenca limit 1
  ),
  agora as (
    select (now() at time zone 'America/Sao_Paulo')::date as hoje,
           (now() at time zone 'America/Sao_Paulo')::time as hora
  ),
  func as (
    select p.id, (p.created_at at time zone 'America/Sao_Paulo')::date as desde
    from public.pessoas p
    where p.tipo = 'funcionario'
      and ((p_pessoa_id is null and p.ativo) or p.id = p_pessoa_id)
  )
  select f.id,
         d.data,
         case
           when pr.id is not null then pr.status::text
           when d.data < f.desde  then 'sem_cadastro'
           else coalesce(
             public._motivo_sem_jornada(f.id, d.data),
             case
               when d.data > agora.hoje then 'futuro'
               when d.data = agora.hoje
                and agora.hora <= cfg.hora_entrada + make_interval(mins => cfg.limite_min)
                 then 'aguardando'
               else 'falta'
             end)
         end,
         pr.primeira_leitura_em,
         to_char(pr.hora_prevista, 'HH24:MI'),
         coalesce(pr.bloqueada, false),
         pr.liberada_em is not null,
         pr.motivo_liberacao
  from func f
  cross join (select g::date as data from generate_series(p_inicio, p_fim, interval '1 day') g) d
  cross join agora
  left join cfg on true
  left join public.presencas pr on pr.pessoa_id = f.id and pr.data = d.data
$$;

revoke execute on function public._dias_presenca(date, date, uuid) from public, anon, authenticated;


-- Conferências comuns às duas funções: perfil e período
create or replace function public._conferir_periodo_rh(p_inicio date, p_fim date)
returns void
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if public.perfil_atual() is distinct from 'admin' and public.perfil_atual() is distinct from 'rh' then
    raise exception 'Acesso restrito ao RH e aos administradores.' using errcode = '42501';
  end if;
  if p_inicio is null or p_fim is null or p_fim < p_inicio then
    raise exception 'Período inválido: a data final deve ser igual ou depois da inicial.' using errcode = '22023';
  end if;
  if p_fim - p_inicio > 92 then
    raise exception 'Período muito longo: escolha até 93 dias.' using errcode = '22023';
  end if;
end;
$$;

revoke execute on function public._conferir_periodo_rh(date, date) from public, anon, authenticated;


-- =====================================================================
-- 2. PAINEL GERENCIAL (RH/admin)
-- =====================================================================
create or replace function public.painel_gerencial(p_inicio date, p_fim date)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_ini timestamptz;
  v_fim timestamptz;
  v_res jsonb;
begin
  perform public._conferir_periodo_rh(p_inicio, p_fim);
  v_ini := p_inicio::timestamp at time zone 'America/Sao_Paulo';
  v_fim := (p_fim + 1)::timestamp at time zone 'America/Sao_Paulo';

  with mov as (
    select m.id, m.pessoa_id, m.entrada_em, m.saida_em, p.tipo,
           (p.tipo = 'funcionario') as func,
           (m.entrada_em at time zone 'America/Sao_Paulo') as local,
           sd.nome as setor_destino
    from public.movimentacoes m
    join public.pessoas p on p.id = m.pessoa_id
    left join public.setores sd on sd.id = m.setor_destino_id
    where m.entrada_em >= v_ini and m.entrada_em < v_fim
  ),
  dias as (
    select dp.*, coalesce(s.nome, 'Sem setor') as setor, p.nome, p.matricula
    from public._dias_presenca(p_inicio, p_fim) dp
    join public.pessoas p on p.id = dp.pessoa_id
    left join public.setores s on s.id = p.setor_id
  ),
  conta as (
    select count(*) filter (where status = 'no_horario')  as no_horario,
           count(*) filter (where status = 'atrasado')    as atrasado,
           count(*) filter (where status = 'fora_limite') as fora_limite,
           count(*) filter (where status = 'falta')       as falta,
           count(*) filter (where liberada)               as liberadas,
           count(*) filter (where status in ('ferias', 'folga', 'afastamento', 'outro')) as ausencias
    from dias
  )
  select jsonb_build_object(
    'periodo', jsonb_build_object('inicio', p_inicio, 'fim', p_fim, 'dias', p_fim - p_inicio + 1,
                                  'hoje', (now() at time zone 'America/Sao_Paulo')::date),
    'configurado', (select hora_entrada is not null from public.config_presenca limit 1),
    'totais', jsonb_build_object(
      'entradas',              (select count(*) from mov),
      'entradas_funcionarios', (select count(*) from mov where func),
      'entradas_externos',     (select count(*) from mov where not func),
      'pessoas_distintas',     (select count(distinct pessoa_id) from mov),
      'externos_distintos',    (select count(distinct pessoa_id) from mov where not func),
      'permanencia_media_min', (select round(avg(extract(epoch from saida_em - entrada_em) / 60))
                                  from mov where saida_em is not null),
      'dentro_agora',          (select count(*) from public.movimentacoes where saida_em is null),
      'alertas',               (select count(*) from public.alertas a
                                 where a.criado_em >= v_ini and a.criado_em < v_fim)
    ),
    'presenca', (select jsonb_build_object(
        'no_horario', no_horario, 'atrasado', atrasado, 'fora_limite', fora_limite,
        'falta', falta, 'liberadas', liberadas, 'ausencias', ausencias,
        'pontualidade', case when no_horario + atrasado + fora_limite + falta > 0
                          then round(100.0 * no_horario / (no_horario + atrasado + fora_limite + falta), 1) end)
      from conta),
    'por_dia', (
      select coalesce(jsonb_agg(x order by x.data), '[]')
      from (
        select d.data,
               (select count(*) from mov where func and local::date = d.data)     as entradas_funcionarios,
               (select count(*) from mov where not func and local::date = d.data) as entradas_externos,
               count(*) filter (where ds.status = 'no_horario')  as no_horario,
               count(*) filter (where ds.status = 'atrasado')    as atrasado,
               count(*) filter (where ds.status = 'fora_limite') as fora_limite,
               count(*) filter (where ds.status = 'falta')       as falta,
               (extract(isodow from d.data)::int = any (coalesce((select dias_semana from public.config_presenca limit 1), '{}'))
                and not exists (select 1 from public.feriados f where f.data = d.data)) as expediente
        from (select g::date as data from generate_series(p_inicio, p_fim, interval '1 day') g) d
        left join dias ds on ds.data = d.data
        group by d.data
      ) x),
    'por_hora', (
      select jsonb_agg(jsonb_build_object('hora', h,
               'entradas', (select count(*) from mov where extract(hour from local)::int = h)) order by h)
      from generate_series(0, 23) h),
    'por_tipo', (
      select coalesce(jsonb_agg(jsonb_build_object('tipo', tipo, 'entradas', n) order by n desc), '[]')
      from (select tipo, count(*) as n from mov group by tipo) t),
    'visitas_por_setor', (
      select coalesce(jsonb_agg(jsonb_build_object('setor', setor, 'entradas', n) order by n desc, setor), '[]')
      from (select coalesce(setor_destino, 'Não informado') as setor, count(*) as n
            from mov where not func group by 1 order by 2 desc, 1 limit 8) t),
    'por_setor', (
      select coalesce(jsonb_agg(jsonb_build_object(
               'setor', setor, 'funcionarios', funcionarios, 'no_horario', no_horario, 'atrasado', atrasado,
               'fora_limite', fora_limite, 'falta', falta,
               'pontualidade', case when no_horario + atrasado + fora_limite + falta > 0
                                 then round(100.0 * no_horario / (no_horario + atrasado + fora_limite + falta), 1) end)
             order by setor), '[]')
      from (select setor, count(distinct pessoa_id) as funcionarios,
                   count(*) filter (where status = 'no_horario')  as no_horario,
                   count(*) filter (where status = 'atrasado')    as atrasado,
                   count(*) filter (where status = 'fora_limite') as fora_limite,
                   count(*) filter (where status = 'falta')       as falta
            from dias group by setor) t),
    'ranking', (
      select coalesce(jsonb_agg(jsonb_build_object(
               'pessoa_id', pessoa_id, 'nome', nome, 'matricula', matricula, 'setor', setor,
               'atrasado', atrasado, 'fora_limite', fora_limite, 'falta', falta)
             order by fora_limite + falta desc, atrasado desc, nome), '[]')
      from (select pessoa_id, nome, matricula, setor,
                   count(*) filter (where status = 'atrasado')    as atrasado,
                   count(*) filter (where status = 'fora_limite') as fora_limite,
                   count(*) filter (where status = 'falta')       as falta
            from dias group by pessoa_id, nome, matricula, setor
            having count(*) filter (where status in ('atrasado', 'fora_limite', 'falta')) > 0
            order by count(*) filter (where status in ('fora_limite', 'falta')) desc,
                     count(*) filter (where status = 'atrasado') desc, nome
            limit 8) t)
  ) into v_res;

  return v_res;
end;
$$;

revoke execute on function public.painel_gerencial(date, date) from public, anon;
grant  execute on function public.painel_gerencial(date, date) to authenticated;


-- =====================================================================
-- 3. FICHA DO FUNCIONÁRIO (RH/admin)
--    Dados, acesso ao app, celulares, situação agora, dias do período,
--    movimentações e alertas. O documento aparece só com o final.
-- =====================================================================
create or replace function public.ficha_funcionario(p_pessoa_id uuid, p_inicio date, p_fim date)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_ini timestamptz;
  v_fim timestamptz;
  v_res jsonb;
begin
  perform public._conferir_periodo_rh(p_inicio, p_fim);
  if not exists (select 1 from public.pessoas where id = p_pessoa_id and tipo = 'funcionario') then
    raise exception 'Funcionário não encontrado.' using errcode = 'P0002';
  end if;
  v_ini := p_inicio::timestamp at time zone 'America/Sao_Paulo';
  v_fim := (p_fim + 1)::timestamp at time zone 'America/Sao_Paulo';

  with dias as (
    select * from public._dias_presenca(p_inicio, p_fim, p_pessoa_id)
  ),
  mov as (
    select m.id, m.entrada_em, m.saida_em, m.metodo_entrada, m.metodo_saida,
           ue.nome as entrada_por, us.nome as saida_por
    from public.movimentacoes m
    left join public.usuarios_sistema ue on ue.id = m.entrada_registrada_por
    left join public.usuarios_sistema us on us.id = m.saida_registrada_por
    where m.pessoa_id = p_pessoa_id and m.entrada_em >= v_ini and m.entrada_em < v_fim
  ),
  conta as (
    select count(*) filter (where status = 'no_horario')  as no_horario,
           count(*) filter (where status = 'atrasado')    as atrasado,
           count(*) filter (where status = 'fora_limite') as fora_limite,
           count(*) filter (where status = 'falta')       as falta,
           count(*) filter (where liberada)               as liberadas,
           count(*) filter (where status in ('ferias', 'folga', 'afastamento', 'outro')) as ausencias,
           to_char(avg((chegada_em at time zone 'America/Sao_Paulo')::time - time '00:00'), 'HH24:MI') as chegada_media
    from dias
  ),
  tempo as (
    select count(distinct (entrada_em at time zone 'America/Sao_Paulo')::date) as dias_com_entrada,
           round(sum(extract(epoch from saida_em - entrada_em) / 60)
                 filter (where saida_em is not null)) as minutos_total,
           count(distinct (entrada_em at time zone 'America/Sao_Paulo')::date)
                 filter (where saida_em is not null) as dias_fechados
    from mov
  )
  select jsonb_build_object(
    'periodo', jsonb_build_object('inicio', p_inicio, 'fim', p_fim,
                                  'hoje', (now() at time zone 'America/Sao_Paulo')::date),
    'configurado', (select hora_entrada is not null from public.config_presenca limit 1),
    'pessoa', (
      select jsonb_build_object(
        'id', p.id, 'nome', p.nome, 'matricula', p.matricula, 'setor', s.nome,
        'documento_tipo', p.documento_tipo, 'documento_final', p.documento_final,
        'ativo', p.ativo, 'criado_em', p.created_at,
        'tem_login', p.auth_user_id is not null, 'ultimo_login', a.last_sign_in_at,
        'convite_expira_em', (select max(cv.expira_em) from public.convites_passkey cv
                               where cv.pessoa_id = p.id and cv.usado_em is null and cv.expira_em > now()))
      from public.pessoas p
      left join public.setores s on s.id = p.setor_id
      left join auth.users a     on a.id = p.auth_user_id
      where p.id = p_pessoa_id),
    'dentro', (
      select jsonb_build_object('movimentacao_id', m.id, 'entrada_em', m.entrada_em)
      from public.movimentacoes m where m.pessoa_id = p_pessoa_id and m.saida_em is null
      order by m.entrada_em desc limit 1),
    'ultima_passagem', (
      select max(greatest(m.entrada_em, coalesce(m.saida_em, m.entrada_em)))
      from public.movimentacoes m where m.pessoa_id = p_pessoa_id),
    'aparelhos', (
      select coalesce(jsonb_agg(jsonb_build_object(
               'dispositivo', c.dispositivo, 'cadastrado_em', c.created_at,
               'ultimo_uso_em', c.ultimo_uso_em, 'revogado_em', c.revogada_em)
             order by c.revogada_em nulls first, c.created_at desc), '[]')
      from public.credenciais_passkey c where c.pessoa_id = p_pessoa_id),
    'resumo', (
      select jsonb_build_object(
        'no_horario', no_horario, 'atrasado', atrasado, 'fora_limite', fora_limite, 'falta', falta,
        'liberadas', liberadas, 'ausencias', ausencias, 'chegada_media', chegada_media,
        'pontualidade', case when no_horario + atrasado + fora_limite + falta > 0
                          then round(100.0 * no_horario / (no_horario + atrasado + fora_limite + falta), 1) end,
        'dias_com_entrada', tempo.dias_com_entrada,
        'minutos_total', coalesce(tempo.minutos_total, 0),
        'media_dia_min', case when tempo.dias_fechados > 0 then round(tempo.minutos_total / tempo.dias_fechados) end)
      from conta, tempo),
    'dias', (
      select coalesce(jsonb_agg(jsonb_build_object(
               'data', data, 'status', status, 'chegada_em', chegada_em, 'prevista', prevista,
               'bloqueada', bloqueada, 'liberada', liberada, 'motivo_liberacao', motivo_liberacao)
             order by data), '[]')
      from dias),
    'movimentacoes', (
      select coalesce(jsonb_agg(jsonb_build_object(
               'id', id, 'entrada_em', entrada_em, 'saida_em', saida_em,
               'metodo_entrada', metodo_entrada, 'metodo_saida', metodo_saida,
               'entrada_por', entrada_por, 'saida_por', saida_por)
             order by entrada_em desc), '[]')
      from (select * from mov order by entrada_em desc limit 500) x),
    'alertas', (
      select coalesce(jsonb_agg(jsonb_build_object(
               'tipo', a.tipo, 'mensagem', a.mensagem, 'criado_em', a.criado_em, 'lido_em', a.lido_em)
             order by a.criado_em desc), '[]')
      from (select * from public.alertas
            where pessoa_id = p_pessoa_id and criado_em >= v_ini and criado_em < v_fim
            order by criado_em desc limit 100) a)
  ) into v_res;

  return v_res;
end;
$$;

revoke execute on function public.ficha_funcionario(uuid, date, date) from public, anon;
grant  execute on function public.ficha_funcionario(uuid, date, date) to authenticated;

-- =====================================================================
-- FIM
-- =====================================================================
