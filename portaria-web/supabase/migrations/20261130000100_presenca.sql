-- =====================================================================
-- SafeAccess Sacchelli — Migration 07
-- Controle de presença dos funcionários (não é ponto oficial / REP).
--
--   config_presenca     horário de entrada único, tolerância (5 min),
--                       limite (15 min), dias da semana, bloqueio
--   feriados            dias sem expediente
--   ausencias           férias, folga, afastamento (sem motivo: LGPD)
--   presencas           1 linha por funcionário por dia: hora da 1ª
--                       chegada (servidor) e situação. Imutável pela API.
--   alertas             avisos para o RH (fora do horário, liberação)
--
--   agora_servidor()              hora oficial do sistema (para as telas)
--   espelho_semana()              bolinhas de segunda a sexta (RH/admin)
--   liberar_entrada_funcionario() libera, com motivo, quem passou do limite
--   marcar_alertas_lidos()        RH/admin
--   consumir_qr_token()           reescrita: aceita o perfil TERMINAL,
--                                 aplica o limite e grava a presença
--   + perfil TERMINAL só lê QR (perfil_atual() devolve null para ele)
--   + documento com foto conferido obrigatório na entrada de externos
--
-- Pré-requisito: migrations 01 a 06 já executadas (06 CONFIRMADA antes).
-- Pode ser executada mais de uma vez (idempotente).
-- =====================================================================


-- =====================================================================
-- 1. PERFIL TERMINAL
--    perfil_atual() passa a devolver o perfil SÓ para operadores da
--    portaria (admin, rh, porteiro). Para o terminal devolve null, então
--    todas as policies e funções que já exigem "perfil_atual() is not null"
--    continuam bloqueando o terminal sem precisar mudar nenhuma delas.
--    O terminal só pode chamar consumir_qr_token() e agora_servidor().
-- =====================================================================
create or replace function public.perfil_atual()
returns public.perfil_usuario
language sql
stable
security definer
set search_path = ''
as $$
  select perfil
  from public.usuarios_sistema
  where id = auth.uid() and ativo and perfil::text <> 'terminal'
$$;

create or replace function public.eh_terminal()
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1 from public.usuarios_sistema
    where id = auth.uid() and ativo and perfil::text = 'terminal'
  )
$$;

revoke execute on function public.eh_terminal() from public, anon;
grant  execute on function public.eh_terminal() to authenticated;


-- =====================================================================
-- 2. HORA DO SERVIDOR (as telas não confiam no relógio do computador)
-- =====================================================================
create or replace function public.agora_servidor()
returns jsonb
language sql
volatile
set search_path = ''
as $$
  select jsonb_build_object(
    'agora', clock_timestamp(),
    'hoje',  (clock_timestamp() at time zone 'America/Sao_Paulo')::date,
    'fuso',  'America/Sao_Paulo'
  )
$$;

revoke execute on function public.agora_servidor() from public, anon;
grant  execute on function public.agora_servidor() to authenticated;


-- =====================================================================
-- 3. TABELAS
-- =====================================================================

-- 3.1 Configuração (uma única linha). hora_entrada nula = ainda não
--     configurado: sem cores e sem bloqueio até o RH/admin preencher.
create table if not exists public.config_presenca (
  id                   uuid primary key default gen_random_uuid(),
  unica                boolean not null default true unique check (unica),
  hora_entrada         time,
  tolerancia_min       int not null default 5  check (tolerancia_min between 0 and 60),
  limite_min           int not null default 15 check (limite_min between 0 and 240),
  bloquear_fora_limite boolean not null default true,
  dias_semana          int[] not null default '{1,2,3,4,5}',   -- ISO: 1 = segunda ... 7 = domingo
  updated_at           timestamptz not null default now(),
  updated_by           uuid references public.usuarios_sistema(id),
  constraint cfg_limite_apos_tolerancia check (limite_min >= tolerancia_min),
  constraint cfg_dias_validos check (
    cardinality(dias_semana) between 1 and 7 and dias_semana <@ '{1,2,3,4,5,6,7}'::int[]
  )
);
insert into public.config_presenca (unica) values (true) on conflict (unica) do nothing;

-- 3.2 Feriados e dias sem expediente
create table if not exists public.feriados (
  id         uuid primary key default gen_random_uuid(),
  data       date not null unique,
  descricao  text not null check (length(btrim(descricao)) between 2 and 80),
  created_at timestamptz not null default now()
);

-- 3.3 Ausências programadas. Sem campo de motivo de propósito: motivo de
--     afastamento costuma ser dado de saúde (dado sensível na LGPD).
do $$ begin
  create type public.tipo_ausencia as enum ('ferias', 'folga', 'afastamento', 'outro');
exception when duplicate_object then null; end $$;

create table if not exists public.ausencias (
  id         uuid primary key default gen_random_uuid(),
  pessoa_id  uuid not null references public.pessoas(id),
  tipo       public.tipo_ausencia not null,
  inicio     date not null,
  fim        date not null,
  criado_por uuid references public.usuarios_sistema(id) default auth.uid(),
  created_at timestamptz not null default now(),
  constraint ausencia_periodo check (fim >= inicio and fim - inicio <= 366)
);
create index if not exists ausencias_pessoa on public.ausencias (pessoa_id, inicio, fim);

-- 3.4 Presença do dia: gravada pelo banco na 1ª chegada (ou tentativa).
--     A configuração usada fica copiada na linha: mudar o horário depois
--     não muda a cor de dias passados.
do $$ begin
  create type public.status_chegada as enum ('no_horario', 'atrasado', 'fora_limite');
exception when duplicate_object then null; end $$;

create table if not exists public.presencas (
  id                  uuid primary key default gen_random_uuid(),
  pessoa_id           uuid not null references public.pessoas(id),
  data                date not null,
  primeira_leitura_em timestamptz not null default now(),
  hora_prevista       time not null,
  tolerancia_min      int not null,
  limite_min          int not null,
  status              public.status_chegada not null,
  bloqueada           boolean not null default false,  -- entrada negada automaticamente
  tentativas          int not null default 1,
  liberada_em         timestamptz,
  liberada_por        uuid references public.usuarios_sistema(id),
  motivo_liberacao    text check (length(motivo_liberacao) <= 300),
  movimentacao_id     uuid references public.movimentacoes(id),
  created_at          timestamptz not null default now(),
  constraint presenca_um_por_dia unique (pessoa_id, data),
  constraint presenca_liberacao_completa check (
    (liberada_em is null) = (liberada_por is null)
    and (liberada_em is null) = (motivo_liberacao is null)
  ),
  constraint presenca_liberada_so_bloqueada check (liberada_em is null or bloqueada)
);
create index if not exists presencas_data on public.presencas (data);

-- 3.5 Alertas para o RH (e visíveis ao porteiro)
do $$ begin
  create type public.tipo_alerta as enum ('fora_do_horario', 'liberacao_manual');
exception when duplicate_object then null; end $$;

create table if not exists public.alertas (
  id          uuid primary key default gen_random_uuid(),
  tipo        public.tipo_alerta not null,
  pessoa_id   uuid references public.pessoas(id),
  presenca_id uuid references public.presencas(id),
  mensagem    text not null,
  criado_em   timestamptz not null default now(),
  lido_em     timestamptz,
  lido_por    uuid references public.usuarios_sistema(id),
  constraint alerta_leitura_completa check ((lido_em is null) = (lido_por is null))
);
create index if not exists alertas_nao_lidos on public.alertas (criado_em desc) where lido_em is null;

-- 3.6 Movimentações: documento com foto conferido (externos)
alter table public.movimentacoes add column if not exists documento_conferido boolean;

-- 3.7 QR: resultado da leitura (o app mostra "fora do horário" sem adivinhar)
alter table public.qr_tokens add column if not exists resultado text;
alter table public.qr_tokens drop constraint if exists qr_resultado_valido;
alter table public.qr_tokens add constraint qr_resultado_valido
  check (resultado is null or resultado in ('entrada', 'saida', 'fora_do_horario'));


-- =====================================================================
-- 4. TRIGGERS DAS TABELAS NOVAS
-- =====================================================================
drop trigger if exists trg_config_presenca_updated_at on public.config_presenca;
create trigger trg_config_presenca_updated_at
  before update on public.config_presenca
  for each row execute function public.set_updated_at();

create or replace function public.config_presenca_autor()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  new.updated_by := coalesce(auth.uid(), new.updated_by);
  return new;
end;
$$;

drop trigger if exists trg_config_presenca_autor on public.config_presenca;
create trigger trg_config_presenca_autor
  before update on public.config_presenca
  for each row execute function public.config_presenca_autor();

-- Ausência só para funcionário; autor = quem está logado
create or replace function public.ausencias_validar()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not exists (select 1 from public.pessoas where id = new.pessoa_id and tipo = 'funcionario') then
    raise exception 'Ausência só pode ser lançada para funcionário.' using errcode = '22023';
  end if;
  if tg_op = 'INSERT' and auth.uid() is not null then
    new.criado_por := auth.uid();
  end if;
  if tg_op = 'UPDATE' then
    new.criado_por := old.criado_por;
  end if;
  return new;
end;
$$;

drop trigger if exists trg_ausencias_validar on public.ausencias;
create trigger trg_ausencias_validar
  before insert or update on public.ausencias
  for each row execute function public.ausencias_validar();

-- Presença: o que foi gravado na chegada não muda nunca.
-- Só pode: marcar a liberação, somar tentativas e ligar a movimentação.
create or replace function public.presencas_imutavel()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if tg_op = 'DELETE' then
    raise exception 'Presença não pode ser apagada.' using errcode = '42501';
  end if;
  if new.pessoa_id <> old.pessoa_id or new.data <> old.data
     or new.primeira_leitura_em <> old.primeira_leitura_em
     or new.hora_prevista <> old.hora_prevista
     or new.tolerancia_min <> old.tolerancia_min or new.limite_min <> old.limite_min
     or new.status <> old.status or new.bloqueada <> old.bloqueada
     or new.tentativas < old.tentativas
     or (old.liberada_em is not null and (new.liberada_em, new.liberada_por, new.motivo_liberacao)
                                          is distinct from (old.liberada_em, old.liberada_por, old.motivo_liberacao))
     or (old.movimentacao_id is not null and new.movimentacao_id is distinct from old.movimentacao_id) then
    raise exception 'O registro de chegada não pode ser alterado.' using errcode = '42501';
  end if;
  return new;
end;
$$;

drop trigger if exists trg_presencas_imutavel on public.presencas;
create trigger trg_presencas_imutavel
  before update or delete on public.presencas
  for each row execute function public.presencas_imutavel();

-- Auditoria automática nas tabelas novas
drop trigger if exists trg_audit_config_presenca on public.config_presenca;
create trigger trg_audit_config_presenca after insert or update or delete on public.config_presenca
  for each row execute function public.registrar_auditoria();
drop trigger if exists trg_audit_feriados on public.feriados;
create trigger trg_audit_feriados after insert or update or delete on public.feriados
  for each row execute function public.registrar_auditoria();
drop trigger if exists trg_audit_ausencias on public.ausencias;
create trigger trg_audit_ausencias after insert or update or delete on public.ausencias
  for each row execute function public.registrar_auditoria();
drop trigger if exists trg_audit_presencas on public.presencas;
create trigger trg_audit_presencas after insert or update or delete on public.presencas
  for each row execute function public.registrar_auditoria();


-- =====================================================================
-- 5. REGRAS DE PRESENÇA (funções internas: ninguém chama pela API)
-- =====================================================================

-- Situação pela hora de chegada. Conta minutos inteiros:
-- 08:05:59 com tolerância 5 = no horário; 08:16 com limite 15 = fora.
create or replace function public._status_chegada(p_hora time, p_prevista time, p_tolerancia int, p_limite int)
returns public.status_chegada
language sql
immutable
set search_path = ''
as $$
  select case
    when floor(extract(epoch from (p_hora - p_prevista)) / 60) <= p_tolerancia then 'no_horario'
    when floor(extract(epoch from (p_hora - p_prevista)) / 60) <= p_limite     then 'atrasado'
    else 'fora_limite'
  end::public.status_chegada
$$;

-- Por que a pessoa NÃO tem expediente nesse dia (null = dia de trabalho)
create or replace function public._motivo_sem_jornada(p_pessoa_id uuid, p_data date)
returns text
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_cfg  public.config_presenca%rowtype;
  v_tipo public.tipo_ausencia;
begin
  select * into v_cfg from public.config_presenca limit 1;
  if v_cfg.hora_entrada is null then
    return 'sem_jornada';
  end if;
  if not (extract(isodow from p_data)::int = any (v_cfg.dias_semana)) then
    return 'fim_de_semana';
  end if;
  if exists (select 1 from public.feriados where data = p_data) then
    return 'feriado';
  end if;
  select tipo into v_tipo
  from public.ausencias
  where pessoa_id = p_pessoa_id and p_data between inicio and fim
  order by created_at desc
  limit 1;
  return v_tipo::text;   -- null se não houver ausência
end;
$$;

-- Avalia uma chegada AGORA: precisa bloquear? já existe presença hoje?
create or replace function public._avaliar_chegada(p_pessoa_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_hoje   date := (now() at time zone 'America/Sao_Paulo')::date;
  v_tipo   public.tipo_pessoa;
  v_pres   public.presencas%rowtype;
  v_cfg    public.config_presenca%rowtype;
  v_motivo text;
  v_status public.status_chegada;
begin
  select tipo into v_tipo from public.pessoas where id = p_pessoa_id;
  if v_tipo is distinct from 'funcionario' then
    return jsonb_build_object('bloquear', false, 'existe', false, 'aplica', false);
  end if;

  select * into v_pres from public.presencas where pessoa_id = p_pessoa_id and data = v_hoje;
  if found then
    return jsonb_build_object(
      'bloquear', v_pres.bloqueada and v_pres.liberada_em is null,
      'existe', true, 'aplica', true,
      'presenca_id', v_pres.id, 'status', v_pres.status, 'data', v_hoje);
  end if;

  v_motivo := public._motivo_sem_jornada(p_pessoa_id, v_hoje);
  if v_motivo is not null then
    return jsonb_build_object('bloquear', false, 'existe', false, 'aplica', false, 'motivo_dia', v_motivo);
  end if;

  select * into v_cfg from public.config_presenca limit 1;
  v_status := public._status_chegada((now() at time zone 'America/Sao_Paulo')::time,
                                     v_cfg.hora_entrada, v_cfg.tolerancia_min, v_cfg.limite_min);
  return jsonb_build_object(
    'bloquear', v_status = 'fora_limite' and v_cfg.bloquear_fora_limite,
    'existe', false, 'aplica', true, 'status', v_status, 'data', v_hoje,
    'hora_prevista', v_cfg.hora_entrada);
end;
$$;

create or replace function public._criar_alerta(
  p_tipo public.tipo_alerta, p_pessoa_id uuid, p_presenca_id uuid, p_mensagem text)
returns void
language sql
security definer
set search_path = ''
as $$
  insert into public.alertas (tipo, pessoa_id, presenca_id, mensagem)
  values (p_tipo, p_pessoa_id, p_presenca_id, p_mensagem);
$$;

-- Grava a tentativa bloqueada (1ª do dia cria a presença e avisa o RH;
-- as seguintes só somam tentativas). Devolve o id da presença.
create or replace function public._registrar_bloqueio(p_pessoa_id uuid)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_cfg  public.config_presenca%rowtype;
  v_hoje date := (now() at time zone 'America/Sao_Paulo')::date;
  v_id   uuid;
  v_novo boolean;
  v_nome text;
begin
  select * into v_cfg from public.config_presenca limit 1;

  insert into public.presencas
    (pessoa_id, data, primeira_leitura_em, hora_prevista, tolerancia_min, limite_min, status, bloqueada)
  values
    (p_pessoa_id, v_hoje, now(), v_cfg.hora_entrada, v_cfg.tolerancia_min, v_cfg.limite_min, 'fora_limite', true)
  on conflict (pessoa_id, data) do update
    set tentativas = public.presencas.tentativas + 1
  returning id, (xmax = 0) into v_id, v_novo;

  if v_novo then
    select nome into v_nome from public.pessoas where id = p_pessoa_id;
    perform public._criar_alerta('fora_do_horario', p_pessoa_id, v_id,
      format('%s chegou às %s, depois do limite (entrada %s + %s min). Entrada bloqueada.',
             v_nome, to_char(now() at time zone 'America/Sao_Paulo', 'HH24:MI'),
             to_char(v_cfg.hora_entrada, 'HH24:MI'), v_cfg.limite_min));
  end if;
  return v_id;
end;
$$;

revoke execute on function public._status_chegada(time, time, int, int) from public, anon, authenticated;
revoke execute on function public._motivo_sem_jornada(uuid, date)       from public, anon, authenticated;
revoke execute on function public._avaliar_chegada(uuid)                from public, anon, authenticated;
revoke execute on function public._criar_alerta(public.tipo_alerta, uuid, uuid, text) from public, anon, authenticated;
revoke execute on function public._registrar_bloqueio(uuid)             from public, anon, authenticated;


-- =====================================================================
-- 6. TODA ENTRADA DE FUNCIONÁRIO PASSA PELA REGRA (trigger)
--    Vale para QR, registro manual e qualquer outro caminho:
--    - entrada bloqueada e não liberada → erro, nada é gravado;
--    - 1ª entrada do dia → grava a presença com a situação;
--    - presença já existente → liga a movimentação, se ainda não ligada.
-- =====================================================================
create or replace function public.movimentacoes_presenca()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_aval jsonb;
  v_cfg  public.config_presenca%rowtype;
begin
  v_aval := public._avaliar_chegada(new.pessoa_id);

  if (v_aval ->> 'bloquear')::boolean then
    raise exception 'Entrada fora do horário limite. Use "Liberar entrada" e informe o motivo.'
      using errcode = 'P0001';
  end if;

  if (v_aval ->> 'existe')::boolean then
    update public.presencas
       set movimentacao_id = new.id
     where id = (v_aval ->> 'presenca_id')::uuid and movimentacao_id is null;
  elsif (v_aval ->> 'aplica')::boolean then
    select * into v_cfg from public.config_presenca limit 1;
    insert into public.presencas
      (pessoa_id, data, primeira_leitura_em, hora_prevista, tolerancia_min, limite_min, status, movimentacao_id)
    values
      (new.pessoa_id, (v_aval ->> 'data')::date, new.entrada_em, v_cfg.hora_entrada,
       v_cfg.tolerancia_min, v_cfg.limite_min, (v_aval ->> 'status')::public.status_chegada, new.id);
  end if;
  return null;
end;
$$;

revoke execute on function public.movimentacoes_presenca() from public, anon, authenticated;

drop trigger if exists trg_movimentacoes_presenca on public.movimentacoes;
create trigger trg_movimentacoes_presenca
  after insert on public.movimentacoes
  for each row execute function public.movimentacoes_presenca();

-- Entradas só pelas funções (que aplicam presença e conferência de documento)
revoke insert on public.movimentacoes from authenticated;

-- registrar_passagem (alternava entrada/saída) não é usada pelas telas nem
-- pelo QR: fica só para o servidor, para ninguém pular a conferência.
revoke execute on function public.registrar_passagem(uuid, public.metodo_registro, uuid, uuid, text, text) from authenticated;


-- =====================================================================
-- 7. REGISTRAR ENTRADA (nova assinatura: documento conferido)
--    Externos: o porteiro precisa confirmar que conferiu o documento com
--    foto. Funcionários: a regra de horário vem do trigger acima.
-- =====================================================================
drop function if exists public.registrar_entrada(uuid, uuid, text, text, text);
drop function if exists public.registrar_entrada_externo(
  public.tipo_pessoa, text, public.tipo_documento, text, text, uuid, text, text, text);

create or replace function public.registrar_entrada(
  p_pessoa_id           uuid,
  p_setor_destino_id    uuid default null,
  p_pessoa_visitada     text default null,
  p_motivo              text default null,
  p_observacao          text default null,
  p_documento_conferido boolean default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_operador uuid := auth.uid();
  v_nome     text;
  v_ativo    boolean;
  v_tipo     public.tipo_pessoa;
  v_aberta   timestamptz;
  v_id       uuid;
  v_entrada  timestamptz;
begin
  if v_operador is null or public.perfil_atual() is null then
    raise exception 'Acesso negado' using errcode = '42501';
  end if;

  select nome, ativo, tipo into v_nome, v_ativo, v_tipo
  from public.pessoas where id = p_pessoa_id
  for update;
  if not found then
    raise exception 'Pessoa não encontrada.' using errcode = 'P0002';
  end if;
  if not v_ativo then
    raise exception 'Cadastro inativo. Procure o RH.' using errcode = '42501';
  end if;
  if v_tipo <> 'funcionario' and p_documento_conferido is not true then
    raise exception 'Confira o documento com foto antes de registrar a entrada.' using errcode = '22023';
  end if;

  if p_setor_destino_id is not null and not exists (
    select 1 from public.setores where id = p_setor_destino_id and ativo
  ) then
    raise exception 'Setor de destino inválido.' using errcode = '22023';
  end if;

  select entrada_em into v_aberta
  from public.movimentacoes
  where pessoa_id = p_pessoa_id and saida_em is null;
  if found then
    raise exception 'Esta pessoa já está dentro (entrada em %).',
      to_char(v_aberta at time zone 'America/Sao_Paulo', 'DD/MM/YYYY "às" HH24:MI')
      using errcode = 'P0001';
  end if;

  insert into public.movimentacoes
    (pessoa_id, metodo_entrada, entrada_registrada_por, setor_destino_id,
     pessoa_visitada, motivo, observacao, documento_conferido)
  values
    (p_pessoa_id, 'manual', v_operador, p_setor_destino_id,
     nullif(btrim(p_pessoa_visitada), ''), nullif(btrim(p_motivo), ''), nullif(btrim(p_observacao), ''),
     case when v_tipo = 'funcionario' then null else true end)
  returning id, entrada_em into v_id, v_entrada;

  return jsonb_build_object(
    'tipo', 'entrada', 'movimentacao_id', v_id, 'pessoa_id', p_pessoa_id,
    'nome', v_nome, 'em', v_entrada,
    'presenca', (select status from public.presencas where movimentacao_id = v_id)
  );
end;
$$;

create or replace function public.registrar_entrada_externo(
  p_tipo                public.tipo_pessoa,
  p_nome                text,
  p_documento_tipo      public.tipo_documento,
  p_documento           text,
  p_empresa             text default null,
  p_setor_destino_id    uuid default null,
  p_pessoa_visitada     text default null,
  p_motivo              text default null,
  p_observacao          text default null,
  p_documento_conferido boolean default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_doc       text;
  v_pessoa_id uuid;
  v_tipo      public.tipo_pessoa;
  v_nova      boolean := false;
begin
  if auth.uid() is null or public.perfil_atual() is null then
    raise exception 'Acesso negado' using errcode = '42501';
  end if;
  if p_tipo = 'funcionario' then
    raise exception 'Funcionários são cadastrados pelo RH.' using errcode = '42501';
  end if;
  if p_documento_tipo is null or nullif(btrim(p_documento), '') is null then
    raise exception 'Informe o tipo e o número do documento.' using errcode = '22023';
  end if;
  if p_documento_conferido is not true then
    raise exception 'Confira o documento com foto antes de registrar a entrada.' using errcode = '22023';
  end if;

  v_doc := public.normalizar_documento(p_documento_tipo, p_documento);
  if p_documento_tipo = 'cpf' and not public.cpf_valido(v_doc) then
    raise exception 'CPF inválido.' using errcode = '22023';
  end if;
  if length(v_doc) < 4 then
    raise exception 'Documento inválido.' using errcode = '22023';
  end if;

  select id, tipo into v_pessoa_id, v_tipo
  from public.pessoas
  where documento_tipo = p_documento_tipo and documento = v_doc
  for update;

  if not found then
    if length(btrim(coalesce(p_nome, ''))) < 3 then
      raise exception 'Informe o nome completo.' using errcode = '22023';
    end if;
    begin
      insert into public.pessoas (tipo, nome, documento_tipo, documento, empresa)
      values (p_tipo, p_nome, p_documento_tipo, v_doc, p_empresa)
      returning id into v_pessoa_id;
      v_nova := true;
    exception when unique_violation then
      select id into v_pessoa_id
      from public.pessoas
      where documento_tipo = p_documento_tipo and documento = v_doc;
    end;
  elsif v_tipo <> 'funcionario' and nullif(btrim(p_empresa), '') is not null then
    update public.pessoas
       set empresa = p_empresa
     where id = v_pessoa_id and empresa is distinct from btrim(p_empresa);
  end if;

  return public.registrar_entrada(
           v_pessoa_id, p_setor_destino_id, p_pessoa_visitada, p_motivo, p_observacao, true)
         || jsonb_build_object('pessoa_nova', v_nova);
end;
$$;

revoke execute on function public.registrar_entrada(uuid, uuid, text, text, text, boolean) from public, anon;
grant  execute on function public.registrar_entrada(uuid, uuid, text, text, text, boolean) to authenticated;
revoke execute on function public.registrar_entrada_externo(
  public.tipo_pessoa, text, public.tipo_documento, text, text, uuid, text, text, text, boolean) from public, anon;
grant  execute on function public.registrar_entrada_externo(
  public.tipo_pessoa, text, public.tipo_documento, text, text, uuid, text, text, text, boolean) to authenticated;


-- =====================================================================
-- 8. LIBERAR ENTRADA FORA DO HORÁRIO (porteiro, RH ou admin)
--    Motivo obrigatório; fica na presença, na movimentação e gera alerta.
-- =====================================================================
create or replace function public.liberar_entrada_funcionario(p_pessoa_id uuid, p_motivo text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_motivo   text := nullif(btrim(coalesce(p_motivo, '')), '');
  v_nome     text;
  v_tipo     public.tipo_pessoa;
  v_ativo    boolean;
  v_aval     jsonb;
  v_pres_id  uuid;
  v_operador text;
begin
  if auth.uid() is null or public.perfil_atual() is null then
    raise exception 'Acesso negado' using errcode = '42501';
  end if;
  if v_motivo is null or length(v_motivo) < 5 then
    raise exception 'Informe o motivo da liberação (mínimo 5 caracteres).' using errcode = '22023';
  end if;
  if length(v_motivo) > 300 then
    raise exception 'Motivo muito longo (máximo 300 caracteres).' using errcode = '22023';
  end if;

  select nome, tipo, ativo into v_nome, v_tipo, v_ativo
  from public.pessoas where id = p_pessoa_id
  for update;
  if not found then
    raise exception 'Pessoa não encontrada.' using errcode = 'P0002';
  end if;
  if v_tipo <> 'funcionario' then
    raise exception 'A liberação fora do horário é só para funcionários.' using errcode = '22023';
  end if;
  if not v_ativo then
    raise exception 'Cadastro inativo. Procure o RH.' using errcode = '42501';
  end if;
  if exists (select 1 from public.movimentacoes where pessoa_id = p_pessoa_id and saida_em is null) then
    raise exception 'Esta pessoa já está dentro.' using errcode = 'P0001';
  end if;

  v_aval := public._avaliar_chegada(p_pessoa_id);
  if not (v_aval ->> 'bloquear')::boolean then
    raise exception 'A entrada desta pessoa não está bloqueada. Use "Registrar entrada".' using errcode = 'P0001';
  end if;

  -- Liberação direta pelo porteiro (sem leitura do QR antes): registra o atraso
  v_pres_id := coalesce((v_aval ->> 'presenca_id')::uuid, public._registrar_bloqueio(p_pessoa_id));

  update public.presencas
     set liberada_em = now(), liberada_por = auth.uid(), motivo_liberacao = v_motivo
   where id = v_pres_id;

  select nome into v_operador from public.usuarios_sistema where id = auth.uid();
  perform public._criar_alerta('liberacao_manual', p_pessoa_id, v_pres_id,
    format('%s liberou a entrada de %s fora do horário. Motivo: %s', v_operador, v_nome, v_motivo));

  return public.registrar_entrada(p_pessoa_id, null, null, null,
           'Entrada liberada fora do horário: ' || v_motivo)
         || jsonb_build_object('liberada', true);
end;
$$;

revoke execute on function public.liberar_entrada_funcionario(uuid, text) from public, anon;
grant  execute on function public.liberar_entrada_funcionario(uuid, text) to authenticated;


-- =====================================================================
-- 9. CONSUMIR QR (reescrita)
--    - aceita operador da portaria OU terminal;
--    - dentro → saída (nunca bloqueada);
--    - fora → aplica o limite: bloqueado grava a tentativa, avisa o RH e
--      queima o QR; liberado registra a entrada (o trigger grava a presença).
-- =====================================================================
create or replace function public.consumir_qr_token(p_token text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_qr     public.qr_tokens%rowtype;
  v_pessoa jsonb;
  v_ativo  boolean;
  v_aberta uuid;
  v_mov    uuid;
  v_aval   jsonb;
  v_pres   public.status_chegada;
begin
  if public.perfil_atual() is null and not public.eh_terminal() then
    raise exception 'Acesso negado' using errcode = '42501';
  end if;

  select * into v_qr
  from public.qr_tokens
  where token_hash = encode(sha256(convert_to(coalesce(p_token, ''), 'UTF8')), 'hex')
  for update;

  if not found then
    return jsonb_build_object('status', 'invalido', 'mensagem', 'QR Code não reconhecido.');
  end if;
  if v_qr.usado_em is not null then
    return jsonb_build_object('status', 'ja_usado', 'mensagem', 'Este QR Code já foi utilizado.');
  end if;
  if v_qr.expira_em <= now() then
    return jsonb_build_object('status', 'expirado', 'mensagem', 'QR Code expirado. Peça para gerar outro.');
  end if;
  if exists (
    select 1 from public.credenciais_passkey
    where id = v_qr.credencial_id and revogada_em is not null
  ) then
    return jsonb_build_object('status', 'revogado', 'mensagem', 'Aparelho bloqueado. Procure o RH.');
  end if;

  -- Trava a pessoa: evita duas leituras simultâneas
  select jsonb_build_object('nome', p.nome, 'matricula', p.matricula, 'setor', s.nome), p.ativo
    into v_pessoa, v_ativo
  from public.pessoas p
  left join public.setores s on s.id = p.setor_id
  where p.id = v_qr.pessoa_id
  for update of p;

  if not v_ativo then
    return jsonb_build_object('status', 'inativo', 'mensagem', 'Cadastro inativo. Procure o RH.');
  end if;

  select id into v_aberta
  from public.movimentacoes
  where pessoa_id = v_qr.pessoa_id and saida_em is null
  for update;

  -- Já está dentro → SAÍDA (a saída nunca é bloqueada)
  if found then
    update public.movimentacoes
       set saida_em = now(), metodo_saida = 'qr', saida_registrada_por = auth.uid()
     where id = v_aberta;

    update public.qr_tokens
       set usado_em = now(), lido_por = auth.uid(), movimentacao_id = v_aberta, resultado = 'saida'
     where id = v_qr.id;

    return jsonb_build_object('status', 'autorizado', 'tipo', 'saida',
                              'movimentacao_id', v_aberta, 'pessoa', v_pessoa);
  end if;

  -- Está fora → ENTRADA, respeitando o limite de horário
  v_aval := public._avaliar_chegada(v_qr.pessoa_id);
  if (v_aval ->> 'bloquear')::boolean then
    perform public._registrar_bloqueio(v_qr.pessoa_id);

    update public.qr_tokens
       set usado_em = now(), lido_por = auth.uid(), resultado = 'fora_do_horario'
     where id = v_qr.id;

    return jsonb_build_object(
      'status', 'fora_do_horario',
      'mensagem', 'Entrada fora do horário limite. O RH foi avisado. Procure a portaria.',
      'pessoa', v_pessoa,
      'pessoa_id', v_qr.pessoa_id,
      'chegada_em', now());
  end if;

  insert into public.movimentacoes (pessoa_id, metodo_entrada, entrada_registrada_por)
  values (v_qr.pessoa_id, 'qr', auth.uid())
  returning id into v_mov;

  update public.qr_tokens
     set usado_em = now(), lido_por = auth.uid(), movimentacao_id = v_mov, resultado = 'entrada'
   where id = v_qr.id;

  select status into v_pres from public.presencas where movimentacao_id = v_mov;

  return jsonb_build_object('status', 'autorizado', 'tipo', 'entrada',
                            'movimentacao_id', v_mov, 'pessoa', v_pessoa, 'presenca', v_pres);
end;
$$;

revoke execute on function public.consumir_qr_token(text) from public, anon;
grant  execute on function public.consumir_qr_token(text) to authenticated;

-- O funcionário vê o resultado do próprio QR
grant select (resultado) on public.qr_tokens to authenticated;


-- =====================================================================
-- 10. BOLINHAS DA SEMANA (RH/admin)
--     Um item por dia de trabalho configurado, com o status:
--       no_horario (verde) · atrasado (laranja) · fora_limite / falta (vermelho)
--       aguardando / futuro / sem_cadastro / sem_jornada (vazio)
--       fim_de_semana / feriado / ferias / folga / afastamento / outro (cinza)
-- =====================================================================
create or replace function public.espelho_semana(
  p_inicio   date default null,
  p_setor_id uuid default null,
  p_termo    text default null
)
returns table (
  pessoa_id uuid,
  nome      text,
  matricula text,
  setor     text,
  dias      jsonb
)
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_cfg   public.config_presenca%rowtype;
  v_hoje  date := (now() at time zone 'America/Sao_Paulo')::date;
  v_hora  time := (now() at time zone 'America/Sao_Paulo')::time;
  v_ini   date;
  v_termo text := nullif(btrim(coalesce(p_termo, '')), '');
  v_like  text;
begin
  if public.perfil_atual() is distinct from 'admin' and public.perfil_atual() is distinct from 'rh' then
    raise exception 'Acesso restrito ao RH e aos administradores.' using errcode = '42501';
  end if;

  select * into v_cfg from public.config_presenca limit 1;
  v_ini := date_trunc('week', coalesce(p_inicio, v_hoje))::date;   -- segunda-feira
  if v_termo is not null then
    v_like := '%' || replace(replace(replace(v_termo, '\', '\\'), '%', '\%'), '_', '\_') || '%';
  end if;

  return query
    with dias as (
      select g::date as data
      from generate_series(v_ini, v_ini + 6, interval '1 day') g
      where extract(isodow from g)::int = any (v_cfg.dias_semana)
    ),
    func as (
      select p.id, p.nome, p.matricula, s.nome as setor,
             (p.created_at at time zone 'America/Sao_Paulo')::date as desde
      from public.pessoas p
      left join public.setores s on s.id = p.setor_id
      where p.tipo = 'funcionario' and p.ativo
        and (p_setor_id is null or p.setor_id = p_setor_id)
        and (v_like is null or p.nome ilike v_like or p.matricula = v_termo)
    )
    select f.id, f.nome, f.matricula, f.setor,
           jsonb_agg(jsonb_build_object(
             'data',        d.data,
             'status',      case
                              when pr.id is not null then pr.status::text
                              when d.data < f.desde  then 'sem_cadastro'
                              else coalesce(
                                public._motivo_sem_jornada(f.id, d.data),
                                case
                                  when d.data > v_hoje then 'futuro'
                                  when d.data = v_hoje
                                   and v_hora <= v_cfg.hora_entrada + make_interval(mins => v_cfg.limite_min)
                                    then 'aguardando'
                                  else 'falta'
                                end)
                            end,
             'chegada_em',  pr.primeira_leitura_em,
             'prevista',    to_char(pr.hora_prevista, 'HH24:MI'),
             'bloqueada',   coalesce(pr.bloqueada, false),
             'liberada',    pr.liberada_em is not null,
             'motivo_liberacao', pr.motivo_liberacao
           ) order by d.data)
    from func f
    cross join dias d
    left join public.presencas pr on pr.pessoa_id = f.id and pr.data = d.data
    group by f.id, f.nome, f.matricula, f.setor
    order by f.nome;
end;
$$;

revoke execute on function public.espelho_semana(date, uuid, text) from public, anon;
grant  execute on function public.espelho_semana(date, uuid, text) to authenticated;


-- =====================================================================
-- 11. ALERTAS: marcar como lidos (RH/admin)
-- =====================================================================
create or replace function public.marcar_alertas_lidos(p_ids uuid[])
returns int
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_n int;
begin
  if public.perfil_atual() is distinct from 'admin' and public.perfil_atual() is distinct from 'rh' then
    raise exception 'Acesso restrito ao RH e aos administradores.' using errcode = '42501';
  end if;
  update public.alertas
     set lido_em = now(), lido_por = auth.uid()
   where id = any (coalesce(p_ids, '{}')) and lido_em is null;
  get diagnostics v_n = row_count;
  return v_n;
end;
$$;

revoke execute on function public.marcar_alertas_lidos(uuid[]) from public, anon;
grant  execute on function public.marcar_alertas_lidos(uuid[]) to authenticated;


-- =====================================================================
-- 12. RESUMO DO DIA: + atrasados e bloqueados (respeita o RLS)
-- =====================================================================
create or replace function public.resumo_portaria()
returns jsonb
language sql
stable
set search_path = ''
as $$
  with hoje as (
    select (date_trunc('day', now() at time zone 'America/Sao_Paulo')
            at time zone 'America/Sao_Paulo') as ini,
           (now() at time zone 'America/Sao_Paulo')::date as dia
  )
  select jsonb_build_object(
    'entradas_hoje',   (select count(*) from public.movimentacoes m, hoje where m.entrada_em >= hoje.ini),
    'saidas_hoje',     (select count(*) from public.movimentacoes m, hoje where m.saida_em >= hoje.ini),
    'dentro_agora',    (select count(*) from public.movimentacoes m where m.saida_em is null),
    'externos_dentro', (select count(*) from public.movimentacoes m
                          join public.pessoas p on p.id = m.pessoa_id
                         where m.saida_em is null and p.tipo <> 'funcionario'),
    'dentro_mais_12h', (select count(*) from public.movimentacoes m
                         where m.saida_em is null and m.entrada_em < now() - interval '12 hours'),
    'atrasados_hoje',  (select count(*) from public.presencas pr, hoje
                         where pr.data = hoje.dia and pr.status <> 'no_horario'),
    'bloqueados_hoje', (select count(*) from public.presencas pr, hoje
                         where pr.data = hoje.dia and pr.bloqueada and pr.liberada_em is null)
  )
$$;


-- =====================================================================
-- 13. VIEW DO HISTÓRICO: + documento conferido (coluna nova no fim)
-- =====================================================================
create or replace view public.vw_movimentacoes
with (security_invoker = true)
as
select
  m.id                    as movimentacao_id,
  m.entrada_em,
  m.saida_em,
  (m.saida_em is null)    as dentro,
  m.metodo_entrada,
  m.metodo_saida,
  p.id                    as pessoa_id,
  p.nome,
  p.tipo,
  p.empresa,
  p.matricula,
  p.documento_final,
  s.nome                  as setor_destino,
  m.pessoa_visitada,
  m.motivo,
  ue.nome                 as entrada_registrada_por,
  us.nome                 as saida_registrada_por,
  m.documento_conferido,
  m.observacao
from public.movimentacoes m
join public.pessoas p          on p.id = m.pessoa_id
left join public.setores s     on s.id = m.setor_destino_id
left join public.usuarios_sistema ue on ue.id = m.entrada_registrada_por
left join public.usuarios_sistema us on us.id = m.saida_registrada_por;


-- =====================================================================
-- 14. SEGURANÇA: RLS E PERMISSÕES DAS TABELAS NOVAS
-- =====================================================================
alter table public.config_presenca enable row level security;
alter table public.feriados        enable row level security;
alter table public.ausencias       enable row level security;
alter table public.presencas       enable row level security;
alter table public.alertas         enable row level security;

revoke all on public.config_presenca, public.feriados, public.ausencias,
              public.presencas, public.alertas from anon, authenticated;

-- Configuração: operadores leem; RH/admin alteram só os campos de regra
grant select on public.config_presenca to authenticated;
grant update (hora_entrada, tolerancia_min, limite_min, bloquear_fora_limite, dias_semana)
  on public.config_presenca to authenticated;
drop policy if exists cfg_select on public.config_presenca;
create policy cfg_select on public.config_presenca for select to authenticated
  using ((select public.perfil_atual()) is not null);
drop policy if exists cfg_update on public.config_presenca;
create policy cfg_update on public.config_presenca for update to authenticated
  using ((select public.perfil_atual()) in ('admin', 'rh'))
  with check ((select public.perfil_atual()) in ('admin', 'rh'));

-- Feriados: operadores leem; RH/admin mantêm
grant select, delete on public.feriados to authenticated;
grant insert (data, descricao), update (data, descricao) on public.feriados to authenticated;
drop policy if exists feriados_select on public.feriados;
create policy feriados_select on public.feriados for select to authenticated
  using ((select public.perfil_atual()) is not null);
drop policy if exists feriados_escrita on public.feriados;
create policy feriados_escrita on public.feriados for all to authenticated
  using ((select public.perfil_atual()) in ('admin', 'rh'))
  with check ((select public.perfil_atual()) in ('admin', 'rh'));

-- Ausências: só RH/admin (e o próprio funcionário lê as dele)
grant select, delete on public.ausencias to authenticated;
grant insert (pessoa_id, tipo, inicio, fim), update (tipo, inicio, fim) on public.ausencias to authenticated;
drop policy if exists ausencias_rh on public.ausencias;
create policy ausencias_rh on public.ausencias for all to authenticated
  using ((select public.perfil_atual()) in ('admin', 'rh'))
  with check ((select public.perfil_atual()) in ('admin', 'rh'));
drop policy if exists ausencias_proprio on public.ausencias;
create policy ausencias_proprio on public.ausencias for select to authenticated
  using (pessoa_id = (select public.pessoa_atual_id()));

-- Presenças: só leitura (gravação só pelo banco). Operadores e o próprio.
grant select on public.presencas to authenticated;
drop policy if exists presencas_select on public.presencas;
create policy presencas_select on public.presencas for select to authenticated
  using ((select public.perfil_atual()) is not null);
drop policy if exists presencas_proprio on public.presencas;
create policy presencas_proprio on public.presencas for select to authenticated
  using (pessoa_id = (select public.pessoa_atual_id()));

-- Alertas: operadores leem (o porteiro libera); marcar lido só pela função
grant select on public.alertas to authenticated;
drop policy if exists alertas_select on public.alertas;
create policy alertas_select on public.alertas for select to authenticated
  using ((select public.perfil_atual()) is not null);

-- Tempo real (Supabase Realtime): a tela recebe o alerta na hora
do $$ begin
  if exists (select 1 from pg_publication where pubname = 'supabase_realtime')
     and not exists (select 1 from pg_publication_tables
                     where pubname = 'supabase_realtime' and schemaname = 'public' and tablename = 'alertas') then
    execute 'alter publication supabase_realtime add table public.alertas';
  end if;
end $$;

-- =====================================================================
-- FIM
-- =====================================================================
