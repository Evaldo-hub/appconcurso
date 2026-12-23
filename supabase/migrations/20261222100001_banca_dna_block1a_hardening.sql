-- Harden Block 1A contracts without changing reservation selection or lease timing.
-- Apply only after 20261219010001-009 and 20261222090001 in an isolated test database.

alter table public.banca_dna_documentos
  add constraint banca_dna_documento_snapshot_unico
  unique (id, prova_id, tipo, versao, sha256, caminho_privado, tamanho_bytes),
  add constraint banca_dna_documento_proveniencia_unico
  unique (id, prova_id, tipo, versao, sha256);

alter table public.banca_dna_tarefas
  add constraint banca_dna_tarefa_prova_unica unique (id, prova_id);

create table public.banca_dna_tarefa_documentos (
  tarefa_id uuid not null,
  prova_id uuid not null,
  tipo text not null check (tipo in ('prova', 'gabarito')),
  documento_id uuid not null,
  documento_versao integer not null check (documento_versao > 0),
  documento_sha256 text not null check (documento_sha256 ~ '^[0-9a-f]{64}$'),
  caminho_privado text not null,
  tamanho_bytes integer not null check (tamanho_bytes between 8 and 20971520),
  inventario_id uuid references public.banca_dna_inventarios(id) on delete restrict,
  criado_em timestamptz not null default clock_timestamp(),
  primary key (tarefa_id, tipo),
  foreign key (tarefa_id, prova_id)
    references public.banca_dna_tarefas(id, prova_id) on delete restrict,
  foreign key (documento_id, prova_id, tipo, documento_versao, documento_sha256, caminho_privado, tamanho_bytes)
    references public.banca_dna_documentos(id, prova_id, tipo, versao, sha256, caminho_privado, tamanho_bytes)
    on delete restrict
);

create index banca_dna_tarefa_documento_lookup
  on public.banca_dna_tarefa_documentos(documento_id, tarefa_id);

create table public.banca_dna_documento_revogacoes (
  documento_id uuid primary key references public.banca_dna_documentos(id) on delete restrict,
  justificativa text not null check (length(trim(justificativa)) between 1 and 2000),
  revogado_por uuid not null references auth.users(id) on delete restrict,
  revogado_em timestamptz not null default clock_timestamp()
);

create table public.banca_dna_tarefa_revisoes_documentais (
  id bigint generated always as identity primary key,
  tarefa_id uuid not null references public.banca_dna_tarefas(id) on delete restrict,
  execucao_id uuid,
  documento_id uuid not null references public.banca_dna_documentos(id) on delete restrict,
  codigo text not null check (codigo in ('DOCUMENTO_REVOGADO', 'EXTRACTION_REVIEW_REQUIRED')),
  motivo text not null check (length(trim(motivo)) between 1 and 2000),
  criado_por uuid references auth.users(id) on delete restrict,
  origem text not null default 'administrador' check (origem in ('administrador', 'worker')),
  criado_em timestamptz not null default clock_timestamp(),
  unique (tarefa_id, documento_id, codigo),
  check ((origem = 'administrador' and criado_por is not null)
      or (origem = 'worker' and criado_por is null))
);

alter table public.banca_dna_extracoes_concluidas
  add column total_extraidas integer not null default 0 check (total_extraidas >= 0),
  add column duplicadas_equivalentes integer not null default 0 check (duplicadas_equivalentes >= 0),
  add column invalidas integer not null default 0 check (invalidas >= 0),
  add column divergentes integer not null default 0 check (divergentes >= 0),
  add column classificacao_validada boolean not null default false,
  add constraint banca_dna_extracao_classificacao_equacao
    check (total_paginas > 0 and (not classificacao_validada or
      total_extraidas = questoes_inseridas + duplicadas_equivalentes + invalidas + divergentes));

create table public.banca_dna_questoes_proveniencia (
  id bigint generated always as identity primary key,
  tarefa_id uuid not null references public.banca_dna_tarefas(id) on delete restrict,
  execucao_id uuid not null,
  pagina_inicial integer not null,
  indice_item integer not null check (indice_item > 0),
  prova_id uuid not null references public.banca_provas_historicas(id) on delete restrict,
  tipo text not null default 'prova' check (tipo = 'prova'),
  numero_questao integer,
  questao_id uuid references public.banca_questoes_historicas(id) on delete restrict,
  documento_id uuid not null references public.banca_dna_documentos(id) on delete restrict,
  documento_versao integer not null check (documento_versao > 0),
  documento_sha256 text not null check (documento_sha256 ~ '^[0-9a-f]{64}$'),
  classificacao text not null check (classificacao in (
    'inserida', 'duplicada_equivalente', 'invalida', 'divergente',
    'pendente_revisao', 'legado_nao_verificado'
  )),
  detalhe text,
  persistida_em timestamptz not null default clock_timestamp(),
  unique (tarefa_id, execucao_id, pagina_inicial, indice_item),
  foreign key (documento_id, prova_id, tipo, documento_versao, documento_sha256)
    references public.banca_dna_documentos(id, prova_id, tipo, versao, sha256)
    on delete restrict,
  check ((classificacao in ('inserida', 'duplicada_equivalente') and questao_id is not null)
      or (classificacao in ('invalida', 'divergente', 'pendente_revisao') and questao_id is null)
      or classificacao = 'legado_nao_verificado')
);

create index banca_dna_questao_proveniencia_questao
  on public.banca_dna_questoes_proveniencia(questao_id, persistida_em desc);
create index banca_dna_questao_proveniencia_documento
  on public.banca_dna_questoes_proveniencia(documento_id, documento_versao, persistida_em desc);
create index banca_dna_questao_proveniencia_tarefa
  on public.banca_dna_questoes_proveniencia(tarefa_id, execucao_id);

alter table public.banca_dna_questoes_proveniencia enable row level security;
revoke all on public.banca_dna_questoes_proveniencia from public, anon, authenticated, service_role;
revoke all on sequence public.banca_dna_questoes_proveniencia_id_seq from public, anon, authenticated, service_role;

alter table public.banca_dna_tarefa_documentos enable row level security;
alter table public.banca_dna_documento_revogacoes enable row level security;
alter table public.banca_dna_tarefa_revisoes_documentais enable row level security;
revoke all on public.banca_dna_tarefa_documentos,
  public.banca_dna_documento_revogacoes, public.banca_dna_tarefa_revisoes_documentais
  from public, anon, authenticated, service_role;
revoke all on sequence public.banca_dna_tarefa_revisoes_documentais_id_seq
  from public, anon, authenticated, service_role;

do $backfill$
begin
  if exists (
    select 1
    from public.banca_dna_tarefas t
    left join public.banca_dna_lotes_extracao l on l.tarefa_id = t.id
    where t.status in ('pending', 'processing') and t.operacao = 'extrair_prova'
    group by t.id
    having count(distinct l.documento_id) > 1
  ) then
    raise exception 'Active extraction tasks reference multiple document versions; resolve them before Block 1A migration';
  end if;
  if exists (
    select 1
    from public.banca_dna_tarefas t
    left join public.banca_dna_lotes_extracao l on l.tarefa_id = t.id
    left join public.banca_dna_documentos current_doc
      on current_doc.prova_id = t.prova_id and current_doc.tipo = 'prova' and current_doc.corrente
    where t.status in ('pending', 'processing') and t.operacao = 'extrair_prova'
    group by t.id
    having count(distinct l.documento_id) = 0 and count(distinct current_doc.id) <> 1
  ) then
    raise exception 'Active extraction task without batches needs exactly one current proof document';
  end if;
  if exists (
    select 1
    from public.banca_dna_tarefas t
    join public.banca_dna_lotes_extracao l on l.tarefa_id = t.id
    left join public.banca_dna_documentos d
      on d.id = l.documento_id and d.prova_id = t.prova_id and d.tipo = 'prova'
    where t.status in ('pending', 'processing') and t.operacao = 'extrair_prova'
      and d.id is null
  ) then
    raise exception 'Active extraction task batches do not reference the matching proof document';
  end if;
end;
$backfill$;

insert into public.banca_dna_tarefa_documentos
  (tarefa_id, prova_id, tipo, documento_id, documento_versao, documento_sha256,
   caminho_privado, tamanho_bytes, inventario_id)
select t.id, t.prova_id, 'prova', d.id, d.versao, d.sha256, d.caminho_privado, d.tamanho_bytes,
  (select i.id from public.banca_dna_inventarios i
   where i.prova_id = t.prova_id and i.documento_id = d.id and i.documento_versao = d.versao
     and i.documento_sha256 = d.sha256 and i.estado = 'active'
   order by i.confirmado_em desc, i.id limit 1)
from public.banca_dna_tarefas t
cross join lateral (
  select coalesce(
    (select l.documento_id from public.banca_dna_lotes_extracao l
      where l.tarefa_id = t.id group by l.documento_id order by l.documento_id limit 1),
    (select d.id from public.banca_dna_documentos d
      where d.prova_id = t.prova_id and d.tipo = 'prova' and d.corrente limit 1)
  ) as documento_id
) snapshot
join public.banca_dna_documentos d
  on d.id = snapshot.documento_id and d.prova_id = t.prova_id and d.tipo = 'prova'
where t.status in ('pending', 'processing') and t.operacao = 'extrair_prova';

insert into public.banca_dna_questoes_proveniencia
  (tarefa_id, execucao_id, pagina_inicial, indice_item, prova_id, numero_questao, questao_id,
   documento_id, documento_versao, documento_sha256, classificacao, detalhe)
select t.id, l.execucao_id, l.pagina_inicial, item.ordinality::integer, t.prova_id,
  case when coalesce(item.value->>'numero', '') ~ '^[1-9][0-9]{0,8}$'
    then (item.value->>'numero')::integer end,
  q.id, d.id, d.versao, d.sha256, 'legado_nao_verificado',
  'Resultado histórico sem classificação verificável pela migration.'
from public.banca_dna_extracoes_concluidas c
join public.banca_dna_tarefas t on t.id = c.tarefa_id
join public.banca_dna_lotes_extracao l on l.tarefa_id = c.tarefa_id and l.execucao_id = c.execucao_id
join public.banca_dna_documentos d on d.id = l.documento_id and d.prova_id = t.prova_id and d.tipo = 'prova'
cross join lateral jsonb_array_elements(
  case when jsonb_typeof(l.resultado->'questoes') = 'array'
    then l.resultado->'questoes' else '[]'::jsonb end
) with ordinality as item(value, ordinality)
left join public.banca_questoes_historicas q
  on q.prova_historica_id = t.prova_id
 and q.numero_questao = case when coalesce(item.value->>'numero', '') ~ '^[1-9][0-9]{0,8}$'
    then (item.value->>'numero')::integer end;

insert into public.banca_dna_tarefa_documentos
  (tarefa_id, prova_id, tipo, documento_id, documento_versao, documento_sha256,
   caminho_privado, tamanho_bytes)
select t.id, t.prova_id, 'gabarito', d.id, d.versao, d.sha256, d.caminho_privado, d.tamanho_bytes
from public.banca_dna_tarefas t
join public.banca_dna_documentos d
  on d.prova_id = t.prova_id and d.tipo = 'gabarito' and d.corrente
where t.status in ('pending', 'processing') and t.operacao = 'extrair_prova';

create function public.banca_dna_proteger_snapshot_tarefa()
returns trigger language plpgsql set search_path = pg_catalog, pg_temp as $$
begin
  raise exception 'Snapshot documental de tarefa e imutavel' using errcode = '23514';
end;
$$;

create trigger banca_dna_tarefa_documento_immutavel
  before update or delete on public.banca_dna_tarefa_documentos
  for each row execute function public.banca_dna_proteger_snapshot_tarefa();

create function public.banca_dna_serializar_edicao_questao_historica()
returns trigger language plpgsql set search_path = pg_catalog, pg_temp as $$
declare
  v_prova uuid;
begin
  if tg_op = 'UPDATE' and new.prova_historica_id is distinct from old.prova_historica_id then
    raise exception 'A questao nao pode ser movida entre provas' using errcode = '23514';
  end if;
  v_prova := case when tg_op = 'DELETE' then old.prova_historica_id else new.prova_historica_id end;
  perform 1 from public.banca_provas_historicas where id = v_prova for update;
  if not found then raise exception 'Prova historica nao encontrada' using errcode = '23503'; end if;
  if tg_op = 'DELETE' then return old; end if;
  return new;
end;
$$;

create trigger banca_dna_serializar_edicao_questao
  before insert or update or delete on public.banca_questoes_historicas
  for each row execute function public.banca_dna_serializar_edicao_questao_historica();

create or replace function public.banca_dna_enfileirar(p_admin uuid, p_prova uuid, p_operacao text)
returns uuid language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare
  v_id uuid;
  v_documento public.banca_dna_documentos%rowtype;
  v_inventario uuid;
begin
  if not exists (select 1 from public.administradores where usuario_id = p_admin) then
    raise exception 'Acesso administrativo necessario' using errcode = '42501';
  end if;
  if p_operacao is null or p_operacao not in ('extrair_prova', 'extrair_gabarito', 'analisar') then
    raise exception 'Operacao invalida' using errcode = '22023';
  end if;
  perform 1 from public.banca_provas_historicas where id = p_prova for update;
  if not found then raise exception 'Prova nao encontrada' using errcode = 'P0002'; end if;

  if p_operacao = 'extrair_prova' then
    select * into v_documento from public.banca_dna_documentos
    where prova_id = p_prova and tipo = 'prova' and corrente for update;
    if not found then
      raise exception 'Versao corrente da prova obrigatoria' using errcode = '22023';
    end if;
    if exists (select 1 from public.banca_dna_documento_revogacoes
      where documento_id = v_documento.id) then
      raise exception 'Documento revogado nao pode ser solicitado' using errcode = '22023';
    end if;
    select i.id into v_inventario from public.banca_dna_inventarios i
    where i.prova_id = p_prova and i.documento_id = v_documento.id
      and i.documento_versao = v_documento.versao and i.documento_sha256 = v_documento.sha256
      and i.estado = 'active'
    order by i.confirmado_em desc, i.id limit 1;
  end if;

  insert into public.banca_dna_tarefas (prova_id, operacao, solicitado_por)
    values (p_prova, p_operacao, p_admin)
    on conflict (prova_id, operacao) where status in ('pending', 'processing') do nothing
    returning id into v_id;
  if v_id is null then
    select id into v_id from public.banca_dna_tarefas
    where prova_id = p_prova and operacao = p_operacao and status in ('pending', 'processing');
    if v_id is null then
      raise exception 'Tarefa mudou durante reserva; tente novamente' using errcode = '40001';
    end if;
    if p_operacao = 'extrair_prova' and not exists (
      select 1 from public.banca_dna_tarefa_documentos s where s.tarefa_id = v_id and s.tipo = 'prova'
    ) then
      raise exception 'Tarefa ativa sem snapshot documental' using errcode = '55000';
    end if;
    return v_id;
  end if;

  insert into public.banca_dna_tarefa_auditoria (tarefa_id, status_novo, tentativa, administrador_id)
    values (v_id, 'pending', 0, p_admin);

  if p_operacao = 'extrair_prova' then
    insert into public.banca_dna_tarefa_documentos
      (tarefa_id, prova_id, tipo, documento_id, documento_versao, documento_sha256,
       caminho_privado, tamanho_bytes, inventario_id)
    values (v_id, p_prova, 'prova', v_documento.id, v_documento.versao, v_documento.sha256,
      v_documento.caminho_privado, v_documento.tamanho_bytes, v_inventario);

    insert into public.banca_dna_tarefa_documentos
      (tarefa_id, prova_id, tipo, documento_id, documento_versao, documento_sha256,
       caminho_privado, tamanho_bytes)
    select v_id, p_prova, 'gabarito', d.id, d.versao, d.sha256, d.caminho_privado, d.tamanho_bytes
    from public.banca_dna_documentos d
    where d.prova_id = p_prova and d.tipo = 'gabarito' and d.corrente
      and not exists (select 1 from public.banca_dna_documento_revogacoes r where r.documento_id = d.id);
  end if;
  return v_id;
end;
$$;

create function public.banca_dna_documentos_da_tarefa(p_tarefa uuid, p_execucao uuid, p_prova uuid)
returns table(
  id uuid, tipo text, caminho_privado text, sha256 text, tamanho_bytes integer,
  versao integer, snapshot_valido boolean, revogado boolean
)
language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
begin
  if not exists (
    select 1 from public.banca_dna_tarefas t
    where t.id = p_tarefa and t.prova_id = p_prova and t.status = 'processing'
      and t.execucao_id = p_execucao and t.lease_ate > clock_timestamp()
  ) then
    raise exception 'Reserva invalida ou expirada' using errcode = '55000';
  end if;
  return query
  select s.documento_id, s.tipo, s.caminho_privado, s.documento_sha256, s.tamanho_bytes,
    s.documento_versao,
    (d.id is not null and d.prova_id = s.prova_id and d.tipo = s.tipo
      and d.versao = s.documento_versao and d.sha256 = s.documento_sha256
      and d.caminho_privado = s.caminho_privado and d.tamanho_bytes = s.tamanho_bytes),
    exists (select 1 from public.banca_dna_documento_revogacoes r where r.documento_id = s.documento_id)
  from public.banca_dna_tarefa_documentos s
  left join public.banca_dna_documentos d on d.id = s.documento_id
  where s.tarefa_id = p_tarefa and s.prova_id = p_prova
  order by case s.tipo when 'prova' then 0 else 1 end;
end;
$$;

create function public.banca_dna_revogar_documento(p_documento uuid, p_justificativa text)
returns void language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare
  v_admin uuid := public.banca_dna_exigir_admin();
  v_prova uuid;
  v_tarefa record;
begin
  if length(coalesce(trim(p_justificativa), '')) not between 1 and 2000 then
    raise exception 'Justificativa obrigatoria' using errcode = '22023';
  end if;
  select prova_id into v_prova from public.banca_dna_documentos where id = p_documento;
  if not found then raise exception 'Documento nao encontrado' using errcode = 'P0002'; end if;
  perform 1 from public.banca_provas_historicas where id = v_prova for update;
  perform 1 from public.banca_dna_documentos where id = p_documento for update;
  insert into public.banca_dna_documento_revogacoes(documento_id, justificativa, revogado_por)
  values (p_documento, trim(p_justificativa), v_admin);
  update public.banca_dna_documentos set corrente = false
  where id = p_documento and corrente;
  insert into public.banca_dna_documental_auditoria
    (inventario_id, documento_id, evento, administrador_id, justificativa, detalhes)
  values (null, p_documento, 'documento_versao_revogada', v_admin, trim(p_justificativa),
    jsonb_build_object('prova_id', v_prova));

  for v_tarefa in
    select t.id, t.execucao_id, t.status
    from public.banca_dna_tarefas t
    join public.banca_dna_tarefa_documentos s on s.tarefa_id = t.id
    where s.documento_id = p_documento
      and t.status in ('pending', 'processing')
    order by t.id
    for update of t
  loop
    insert into public.banca_dna_tarefa_revisoes_documentais
      (tarefa_id, execucao_id, documento_id, codigo, motivo, criado_por)
    values (v_tarefa.id, v_tarefa.execucao_id, p_documento, 'DOCUMENTO_REVOGADO',
      trim(p_justificativa), v_admin)
    on conflict (tarefa_id, documento_id, codigo) do nothing;
    update public.banca_dna_tarefas set status = 'failed', execucao_id = null, lease_ate = null,
      ultimo_erro = 'DOCUMENT_REVOKED', concluido_em = clock_timestamp()
    where id = v_tarefa.id;
    insert into public.banca_dna_tarefa_auditoria
      (tarefa_id, status_anterior, status_novo, tentativa, execucao_id, erro, administrador_id)
    values (v_tarefa.id, v_tarefa.status, 'failed',
      (select tentativas from public.banca_dna_tarefas where id = v_tarefa.id),
      v_tarefa.execucao_id, 'DOCUMENT_REVOKED', v_admin);
  end loop;
end;
$$;

create or replace function public.banca_dna_exigir_documento_corrente_lote()
returns trigger language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare
  v_prova uuid;
begin
  select prova_id into v_prova from public.banca_dna_tarefas where id = new.tarefa_id;
  if not found then raise exception 'Tarefa nao encontrada' using errcode = 'P0002'; end if;
  perform 1 from public.banca_provas_historicas where id = v_prova for update;
  if not exists (
    select 1 from public.banca_dna_tarefa_documentos s
    join public.banca_dna_documentos d on d.id = s.documento_id
    where s.tarefa_id = new.tarefa_id and s.prova_id = v_prova and s.tipo = 'prova'
      and s.documento_id = new.documento_id and d.prova_id = s.prova_id
      and d.versao = s.documento_versao and d.sha256 = s.documento_sha256
      and d.caminho_privado = s.caminho_privado and d.tamanho_bytes = s.tamanho_bytes
      and not exists (select 1 from public.banca_dna_documento_revogacoes r where r.documento_id = d.id)
  ) then
    raise exception 'Snapshot documental ausente, divergente ou revogado' using errcode = '40001';
  end if;
  return new;
end;
$$;

create or replace function public.banca_dna_exigir_documento_corrente_conclusao()
returns trigger language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare
  v_prova uuid;
begin
  select prova_id into v_prova from public.banca_dna_tarefas
  where id = new.tarefa_id and execucao_id = new.execucao_id;
  if not found then raise exception 'Execucao nao corresponde a tarefa' using errcode = '22023'; end if;
  perform 1 from public.banca_provas_historicas where id = v_prova for update;
  if not exists (
    select 1 from public.banca_dna_tarefa_documentos s
    join public.banca_dna_documentos d on d.id = s.documento_id
    where s.tarefa_id = new.tarefa_id and s.prova_id = v_prova and s.tipo = 'prova'
      and s.documento_id = new.documento_id and d.prova_id = s.prova_id
      and d.versao = s.documento_versao and d.sha256 = s.documento_sha256
      and d.caminho_privado = s.caminho_privado and d.tamanho_bytes = s.tamanho_bytes
      and not exists (select 1 from public.banca_dna_documento_revogacoes r where r.documento_id = d.id)
  ) or not exists (
    select 1 from public.banca_dna_lotes_extracao l
    where l.tarefa_id = new.tarefa_id and l.execucao_id = new.execucao_id
      and l.documento_id = new.documento_id
  ) or exists (
    select 1 from public.banca_dna_lotes_extracao l
    where l.tarefa_id = new.tarefa_id and l.execucao_id = new.execucao_id
      and l.documento_id <> new.documento_id
  ) then
    raise exception 'Snapshot documental mudou ou foi revogado antes da conclusao' using errcode = '40001';
  end if;
  return new;
end;
$$;

create or replace function public.banca_dna_finalizar_tarefa(p_id uuid, p_execucao uuid, p_erro text)
returns text language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare
  v_tarefa public.banca_dna_tarefas%rowtype;
  v_status text;
begin
  if p_id is null or p_execucao is null or (p_erro is not null and p_erro !~ '^[A-Z0-9_]{1,100}$') then
    raise exception 'Parametros invalidos' using errcode = '22023';
  end if;
  select * into v_tarefa from public.banca_dna_tarefas where id = p_id for update;
  if not found then raise exception 'Tarefa nao encontrada' using errcode = 'P0002'; end if;
  if v_tarefa.status = 'failed' and v_tarefa.ultimo_erro = 'DOCUMENT_REVOKED'
      and exists (select 1 from public.banca_dna_tarefa_revisoes_documentais r
        where r.tarefa_id = p_id and r.execucao_id = p_execucao) then
    return 'failed';
  end if;
  if v_tarefa.status <> 'processing' or v_tarefa.execucao_id <> p_execucao
      or v_tarefa.lease_ate <= clock_timestamp() then
    raise exception 'Reserva invalida ou expirada' using errcode = '55000';
  end if;
  v_status := case when p_erro is null then 'completed' when v_tarefa.tentativas >= 3 then 'failed' else 'pending' end;
  update public.banca_dna_tarefas set status = v_status, execucao_id = null, lease_ate = null,
    ultimo_erro = p_erro, concluido_em = case when v_status in ('completed', 'failed') then clock_timestamp() else null end
  where id = p_id;
  insert into public.banca_dna_tarefa_auditoria (tarefa_id, status_anterior, status_novo, tentativa, execucao_id, erro)
  values (p_id, 'processing', v_status, v_tarefa.tentativas, p_execucao, p_erro);
  return v_status;
end;
$$;

revoke all on function public.banca_dna_solicitar_extracao(uuid,uuid)
  from public, anon, authenticated, service_role;
drop function public.banca_dna_solicitar_extracao(uuid,uuid);

create function public.banca_dna_solicitar_extracao(p_prova uuid)
returns uuid language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare
  v_admin uuid := public.banca_dna_exigir_admin();
begin
  return public.banca_dna_enfileirar(v_admin, p_prova, 'extrair_prova');
end;
$$;

create or replace function public.banca_dna_preparar_importacao(p_id uuid, p_dados jsonb)
returns void language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare
  v_admin uuid := public.banca_dna_exigir_admin();
  v_existing public.banca_dna_importacoes%rowtype;
begin
  if p_id is null or jsonb_typeof(p_dados) is distinct from 'object'
      or coalesce(p_dados->'prova'->>'sha256','') !~ '^[0-9a-f]{64}$'
      or jsonb_typeof(p_dados->'gabarito') not in ('null', 'object')
      or (jsonb_typeof(p_dados->'gabarito') = 'object'
        and coalesce(p_dados->'gabarito'->>'sha256','') !~ '^[0-9a-f]{64}$') then
    raise exception 'Dados invalidos' using errcode = '22023';
  end if;
  insert into public.banca_dna_importacoes(id, administrador_id, dados)
    values (p_id, v_admin, p_dados) on conflict (id) do nothing;
  select * into v_existing from public.banca_dna_importacoes where id = p_id for update;
  if v_existing.administrador_id is distinct from v_admin or v_existing.dados is distinct from p_dados then
    raise exception 'Identificador ja usado com dados diferentes' using errcode = '23505';
  end if;
end;
$$;

create or replace function public.banca_dna_concluir_importacao(p_id uuid)
returns uuid language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare
  v_admin uuid := public.banca_dna_exigir_admin();
  v_import public.banca_dna_importacoes%rowtype;
  v_prova uuid;
  v_tipo text;
  v_doc jsonb;
  v_caminho text;
begin
  select * into v_import from public.banca_dna_importacoes where id = p_id for update;
  if not found or v_import.administrador_id <> v_admin then
    raise exception 'Importacao nao encontrada' using errcode = 'P0002';
  end if;
  if v_import.prova_id is not null then return v_import.prova_id; end if;
  if not exists (select 1 from storage.objects o where o.bucket_id = 'banca-dna-historicos'
      and o.name = p_id::text || '/prova.pdf') then
    raise exception 'Arquivo da prova indisponivel' using errcode = 'P0002';
  end if;
  if jsonb_typeof(v_import.dados->'gabarito') = 'object'
      and not exists (select 1 from storage.objects o where o.bucket_id = 'banca-dna-historicos'
        and o.name = p_id::text || '/gabarito.pdf') then
    raise exception 'Arquivo do gabarito indisponivel' using errcode = 'P0002';
  end if;
  insert into public.banca_provas_historicas
    (banca, orgao, concurso_nome, ano, cargo, disciplina, prova_arquivo_path, gabarito_arquivo_path, criado_por)
  values (v_import.dados->>'banca', v_import.dados->>'instituicao', v_import.dados->>'concurso',
    (v_import.dados->>'ano')::integer, v_import.dados->>'cargo', v_import.dados->>'disciplina',
    p_id::text || '/prova.pdf',
    case when jsonb_typeof(v_import.dados->'gabarito') = 'object' then p_id::text || '/gabarito.pdf' end,
    v_admin)
  returning id into v_prova;
  foreach v_tipo in array array['prova','gabarito'] loop
    v_doc := v_import.dados->v_tipo;
    if jsonb_typeof(v_doc) = 'object' then
      v_caminho := p_id::text || '/' || v_tipo || '.pdf';
      insert into public.banca_dna_documentos
        (prova_id,tipo,nome_original,caminho_privado,sha256,tamanho_bytes,enviado_por)
      values (v_prova,v_tipo,v_doc->>'nome',v_caminho,v_doc->>'sha256',
        (v_doc->>'tamanho')::integer,v_admin);
    end if;
  end loop;
  update public.banca_dna_importacoes set prova_id=v_prova, concluido_em=clock_timestamp()
  where id=p_id;
  return v_prova;
end;
$$;

drop function public.banca_dna_preparar_importacao(uuid,uuid,jsonb);
drop function public.banca_dna_concluir_importacao(uuid,uuid);

revoke all on function public.banca_dna_enfileirar(uuid,uuid,text),
  public.banca_dna_documentos_da_tarefa(uuid,uuid,uuid),
  public.banca_dna_revogar_documento(uuid,text),
  public.banca_dna_proteger_snapshot_tarefa(),
  public.banca_dna_exigir_documento_corrente_lote(),
  public.banca_dna_exigir_documento_corrente_conclusao()
  from public, anon, authenticated, service_role;
revoke all on function public.banca_dna_solicitar_extracao(uuid),
  public.banca_dna_preparar_importacao(uuid,jsonb),
  public.banca_dna_concluir_importacao(uuid)
  from public, anon, service_role;
grant execute on function public.banca_dna_solicitar_extracao(uuid),
  public.banca_dna_preparar_importacao(uuid,jsonb),
  public.banca_dna_concluir_importacao(uuid)
  to authenticated;
grant execute on function public.banca_dna_documentos_da_tarefa(uuid,uuid,uuid)
  to service_role;

create function public.banca_dna_normalizar_texto(p_texto text)
returns text language sql immutable set search_path = pg_catalog, pg_temp as $$
  select regexp_replace(normalize(trim(p_texto), NFC), '[[:space:]]+', ' ', 'g')
$$;

create function public.banca_dna_questao_objetiva_valida(p_item jsonb)
returns boolean language sql immutable set search_path = pg_catalog, pg_temp as $$
  select coalesce(jsonb_typeof(p_item) = 'object'
    and jsonb_typeof(p_item->'enunciado') = 'string'
    and length(trim(p_item->>'enunciado')) > 0
    and jsonb_typeof(p_item->'alternativas') = 'object'
    and (p_item->'alternativas') ?& array['A', 'B', 'C', 'D', 'E']
    and (p_item->'alternativas') - array['A', 'B', 'C', 'D', 'E'] = '{}'::jsonb
    and jsonb_typeof(p_item->'alternativas'->'A') = 'string'
    and jsonb_typeof(p_item->'alternativas'->'B') = 'string'
    and jsonb_typeof(p_item->'alternativas'->'C') = 'string'
    and jsonb_typeof(p_item->'alternativas'->'D') = 'string'
    and jsonb_typeof(p_item->'alternativas'->'E') = 'string'
    and length(trim(p_item->'alternativas'->>'A')) > 0
    and length(trim(p_item->'alternativas'->>'B')) > 0
    and length(trim(p_item->'alternativas'->>'C')) > 0
    and length(trim(p_item->'alternativas'->>'D')) > 0
    and length(trim(p_item->'alternativas'->>'E')) > 0, false)
$$;

create function public.banca_dna_questoes_equivalentes(
  p_enunciado_existente text,
  p_alternativas_existentes jsonb,
  p_item_novo jsonb
)
returns boolean language sql immutable set search_path = pg_catalog, pg_temp as $$
  select coalesce(public.banca_dna_normalizar_texto(p_enunciado_existente)
      = public.banca_dna_normalizar_texto(p_item_novo->>'enunciado')
    and public.banca_dna_normalizar_texto(p_alternativas_existentes->>'A')
      = public.banca_dna_normalizar_texto(p_item_novo->'alternativas'->>'A')
    and public.banca_dna_normalizar_texto(p_alternativas_existentes->>'B')
      = public.banca_dna_normalizar_texto(p_item_novo->'alternativas'->>'B')
    and public.banca_dna_normalizar_texto(p_alternativas_existentes->>'C')
      = public.banca_dna_normalizar_texto(p_item_novo->'alternativas'->>'C')
    and public.banca_dna_normalizar_texto(p_alternativas_existentes->>'D')
      = public.banca_dna_normalizar_texto(p_item_novo->'alternativas'->>'D')
    and public.banca_dna_normalizar_texto(p_alternativas_existentes->>'E')
      = public.banca_dna_normalizar_texto(p_item_novo->'alternativas'->>'E'), false)
$$;

create or replace function public.banca_dna_gravar_lote_prova(
  p_tarefa uuid, p_execucao uuid, p_documento uuid, p_sha256 text,
  p_inicio integer, p_fim integer, p_total integer, p_modelo text, p_resultado jsonb
) returns void language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare
  v_tarefa public.banca_dna_tarefas%rowtype;
  v_existente public.banca_dna_lotes_extracao%rowtype;
  v_prova uuid;
  v_item jsonb;
begin
  select prova_id into v_prova from public.banca_dna_tarefas where id = p_tarefa;
  if not found then raise exception 'Tarefa nao encontrada' using errcode = 'P0002'; end if;
  perform 1 from public.banca_provas_historicas where id = v_prova for update;
  select * into v_tarefa from public.banca_dna_tarefas where id = p_tarefa for update;
  if v_tarefa.operacao <> 'extrair_prova' or v_tarefa.status <> 'processing'
      or v_tarefa.execucao_id is distinct from p_execucao or v_tarefa.lease_ate <= clock_timestamp() then
    raise exception 'Reserva invalida ou expirada' using errcode = '55000';
  end if;
  if not exists (
    select 1
    from public.banca_dna_tarefa_documentos s
    join public.banca_dna_documentos d on d.id = s.documento_id
    where s.tarefa_id = p_tarefa and s.prova_id = v_tarefa.prova_id and s.tipo = 'prova'
      and s.documento_id = p_documento and s.documento_sha256 = p_sha256
      and d.versao = s.documento_versao and d.sha256 = s.documento_sha256
      and d.caminho_privado = s.caminho_privado and d.tamanho_bytes = s.tamanho_bytes
      and not exists (
        select 1 from public.banca_dna_documento_revogacoes r where r.documento_id = d.id
      )
  ) then
    raise exception 'Snapshot documental ausente, divergente ou revogado' using errcode = '40001';
  end if;
  if p_inicio is null or p_fim is null or p_total is null or p_inicio < 1 or p_fim < p_inicio
      or p_fim > least(p_inicio + 4, 1000) or p_total < p_fim or p_total > 1000
      or nullif(trim(p_modelo), '') is null or length(p_modelo) > 1000
      or p_sha256 !~ '^[0-9a-f]{64}$'
      or jsonb_typeof(p_resultado) is distinct from 'object'
      or (case when jsonb_typeof(p_resultado) = 'object'
        then jsonb_object_length(p_resultado) <> 2 else true end)
      or not (p_resultado ?& array['questoes', 'gabaritos'])
      or jsonb_typeof(p_resultado->'questoes') is distinct from 'array'
      or jsonb_typeof(p_resultado->'gabaritos') is distinct from 'array' then
    raise exception 'Lote invalido' using errcode = '22023';
  end if;
  if jsonb_array_length(p_resultado->'questoes') > 100
      or jsonb_array_length(p_resultado->'gabaritos') <> 0 then
    raise exception 'Lote invalido' using errcode = '22023';
  end if;
  for v_item in select value from jsonb_array_elements(p_resultado->'questoes') loop
    if jsonb_typeof(v_item) <> 'object'
        or (case when jsonb_typeof(v_item) = 'object'
          then jsonb_object_length(v_item) <> 7 else true end)
        or not (v_item ?& array['numero', 'enunciado', 'alternativas', 'disciplina', 'assunto', 'origem', 'incertezas'])
        or coalesce(v_item->>'numero', '') !~ '^[1-9][0-9]{0,8}$'
        or jsonb_typeof(v_item->'enunciado') not in ('string', 'null')
        or (jsonb_typeof(v_item->'enunciado') = 'string' and length(v_item->>'enunciado') > 10000)
        or jsonb_typeof(v_item->'disciplina') not in ('string', 'null')
        or jsonb_typeof(v_item->'assunto') not in ('string', 'null')
        or (jsonb_typeof(v_item->'disciplina') = 'string'
          and length(trim(v_item->>'disciplina')) not between 1 and 1000)
        or (jsonb_typeof(v_item->'assunto') = 'string'
          and length(trim(v_item->>'assunto')) not between 1 and 1000)
        or jsonb_typeof(v_item->'origem') is distinct from 'object'
        or (case when jsonb_typeof(v_item->'origem') = 'object'
          then jsonb_object_length(v_item->'origem') <> 2 else true end)
        or not (v_item->'origem' ?& array['pagina', 'trecho'])
        or coalesce(v_item->'origem'->>'pagina', '') !~ '^[1-9][0-9]{0,3}$'
        or (v_item->'origem'->>'pagina')::integer not between p_inicio and p_fim
        or jsonb_typeof(v_item->'origem'->'trecho') is distinct from 'string'
        or length(trim(v_item->'origem'->>'trecho')) not between 1 and 2000
        or jsonb_typeof(v_item->'alternativas') is distinct from 'object'
        or (case when jsonb_typeof(v_item->'alternativas') = 'object'
          then jsonb_object_length(v_item->'alternativas') <> 5 else true end)
        or not ((v_item->'alternativas') ?& array['A', 'B', 'C', 'D', 'E'])
        or jsonb_typeof(v_item->'incertezas') is distinct from 'array'
        or (case when jsonb_typeof(v_item->'incertezas') = 'array'
          then jsonb_array_length(v_item->'incertezas') > 30 else true end)
        or exists (
          select 1 from jsonb_array_elements(
            case when jsonb_typeof(v_item->'incertezas') = 'array'
              then v_item->'incertezas' else '[]'::jsonb end
          ) uncertainty(value)
          where jsonb_typeof(uncertainty.value) is distinct from 'string'
            or length(trim(uncertainty.value #>> '{}')) not between 1 and 1000
        ) then
      raise exception 'Estrutura da questao invalida no lote' using errcode = '22023';
    end if;
  end loop;
  select * into v_existente from public.banca_dna_lotes_extracao
    where tarefa_id = p_tarefa and execucao_id = p_execucao and pagina_inicial = p_inicio;
  if found then
    if (v_existente.documento_id, v_existente.pagina_final, v_existente.total_paginas,
        v_existente.modelo, v_existente.resultado)
        is distinct from (p_documento, p_fim, p_total, trim(p_modelo), p_resultado) then
      raise exception 'Lote ja existe com conteudo diferente' using errcode = '23505';
    end if;
    return;
  end if;
  if exists (
    select 1 from public.banca_dna_lotes_extracao l
    where l.tarefa_id = p_tarefa and l.execucao_id = p_execucao
      and (l.documento_id <> p_documento or l.total_paginas <> p_total
        or (l.pagina_inicial <= p_fim and l.pagina_final >= p_inicio))
  ) then
    raise exception 'Lotes inconsistentes ou sobrepostos' using errcode = '22023';
  end if;
  insert into public.banca_dna_lotes_extracao
    (tarefa_id, execucao_id, documento_id, pagina_inicial, pagina_final,
     total_paginas, modelo, versao_prompt, resultado)
  values
    (p_tarefa, p_execucao, p_documento, p_inicio, p_fim, p_total,
     trim(p_modelo), 'banca-extracao-v2', p_resultado);
end;
$$;

create or replace function public.banca_dna_gravar_lote_prova_v2(
  p_tarefa uuid, p_execucao uuid, p_documento uuid, p_sha256 text,
  p_inicio integer, p_fim integer, p_total integer, p_modelo text, p_resultado jsonb
) returns void language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare
  v_prompt text;
begin
  select versao_prompt into v_prompt from public.banca_dna_lotes_extracao
    where tarefa_id = p_tarefa and execucao_id = p_execucao and pagina_inicial = p_inicio;
  if found and v_prompt <> 'banca-extracao-v2' then
    raise exception 'Lote existente usa outra versao do prompt' using errcode = '23505';
  end if;
  perform public.banca_dna_gravar_lote_prova(
    p_tarefa, p_execucao, p_documento, p_sha256, p_inicio, p_fim, p_total, p_modelo, p_resultado
  );
end;
$$;

create or replace function public.banca_dna_exigir_questoes_inseridas()
returns trigger language plpgsql set search_path = pg_catalog, pg_temp as $$
begin
  if new.classificacao_validada is distinct from true or new.total_extraidas < 1
      or new.invalidas <> 0 or new.divergentes <> 0
      or new.total_extraidas <> new.questoes_inseridas + new.duplicadas_equivalentes
        + new.invalidas + new.divergentes then
    raise exception 'Classificacao incompleta ou requer revisao humana' using errcode = '23514';
  end if;
  return new;
end;
$$;

drop function public.banca_dna_concluir_prova(uuid,uuid);

create function public.banca_dna_concluir_prova(p_tarefa uuid, p_execucao uuid)
returns jsonb language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare
  v_tarefa public.banca_dna_tarefas%rowtype;
  v_lote public.banca_dna_lotes_extracao%rowtype;
  v_existente public.banca_questoes_historicas%rowtype;
  v_prova uuid;
  v_documento public.banca_dna_tarefa_documentos%rowtype;
  v_preview jsonb := '[]'::jsonb;
  v_entry jsonb;
  v_previous jsonb;
  v_item jsonb;
  v_proxima integer := 1;
  v_total_paginas integer;
  v_total integer := 0;
  v_inseridas integer := 0;
  v_duplicadas integer := 0;
  v_invalidas integer := 0;
  v_divergentes integer := 0;
  v_numero integer;
  v_indice integer;
  v_classificacao text;
  v_detalhe text;
  v_questao uuid;
  v_bad boolean := false;
  v_seen boolean;
begin
  select prova_id into v_prova from public.banca_dna_tarefas where id = p_tarefa;
  if not found then raise exception 'Tarefa nao encontrada' using errcode = 'P0002'; end if;
  perform 1 from public.banca_provas_historicas where id = v_prova for update;
  perform 1 from public.banca_questoes_historicas q
    where q.prova_historica_id = v_prova order by q.id for update nowait;
  select * into v_tarefa from public.banca_dna_tarefas where id = p_tarefa for update;
  if v_tarefa.status = 'completed' then
    return (
      select jsonb_build_object(
        'status', 'completed', 'taskId', c.tarefa_id, 'inserted', c.questoes_inseridas,
        'totalExtracted', c.total_extraidas, 'duplicatesEquivalent', c.duplicadas_equivalentes
      )
      from public.banca_dna_extracoes_concluidas c
      where c.tarefa_id = p_tarefa and c.execucao_id = p_execucao
    );
  end if;
  if v_tarefa.operacao <> 'extrair_prova' or v_tarefa.status <> 'processing'
      or v_tarefa.execucao_id is distinct from p_execucao or v_tarefa.lease_ate <= clock_timestamp() then
    raise exception 'Reserva invalida ou expirada' using errcode = '55000';
  end if;
  select * into v_documento from public.banca_dna_tarefa_documentos s
  where s.tarefa_id = p_tarefa and s.tipo = 'prova';
  if not found or not exists (
    select 1 from public.banca_dna_documentos d
    where d.id = v_documento.documento_id and d.prova_id = v_documento.prova_id
      and d.tipo = 'prova' and d.versao = v_documento.documento_versao
      and d.sha256 = v_documento.documento_sha256
      and d.caminho_privado = v_documento.caminho_privado
      and d.tamanho_bytes = v_documento.tamanho_bytes
      and not exists (
        select 1 from public.banca_dna_documento_revogacoes r
        where r.documento_id = d.id
      )
  ) then
    raise exception 'Snapshot documental ausente, divergente ou revogado' using errcode = '40001';
  end if;

  for v_lote in
    select * from public.banca_dna_lotes_extracao
    where tarefa_id = p_tarefa and execucao_id = p_execucao order by pagina_inicial
  loop
    if v_lote.pagina_inicial <> v_proxima or v_lote.documento_id <> v_documento.documento_id then
      raise exception 'Lotes incompletos ou inconsistentes' using errcode = '22023';
    end if;
    if v_total_paginas is not null and v_total_paginas <> v_lote.total_paginas then
      raise exception 'Total de paginas divergente entre lotes' using errcode = '22023';
    end if;
    v_proxima := v_lote.pagina_final + 1;
    v_total_paginas := v_lote.total_paginas;
    for v_item, v_indice in
      select value, ordinality::integer from jsonb_array_elements(v_lote.resultado->'questoes')
        with ordinality
    loop
      v_total := v_total + 1;
      v_numero := (v_item->>'numero')::integer;
      if not public.banca_dna_questao_objetiva_valida(v_item) then
        v_classificacao := 'invalida';
        v_detalhe := 'Questao incompleta ou fora do formato objetivo A-E.';
        v_questao := null;
        v_bad := true;
        v_invalidas := v_invalidas + 1;
      else
        select * into v_existente from public.banca_questoes_historicas q
        where q.prova_historica_id = v_prova and q.numero_questao = v_numero
        for update;
        if found then
          if public.banca_dna_questoes_equivalentes(v_existente.enunciado, v_existente.alternativas, v_item) then
            v_classificacao := 'duplicada_equivalente';
            v_detalhe := null;
            v_questao := v_existente.id;
            v_duplicadas := v_duplicadas + 1;
          else
            v_classificacao := 'divergente';
            v_detalhe := 'Ja existe questao com o mesmo numero e conteudo divergente.';
            v_questao := null;
            v_bad := true;
            v_divergentes := v_divergentes + 1;
          end if;
        else
          v_seen := false;
          select value into v_previous
          from jsonb_array_elements(v_preview) with ordinality as previous(value, ordinal)
          where previous.value->>'numero' = v_numero::text
            and previous.value->>'classificacao' in
              ('inserida', 'duplicada_equivalente', 'divergente', 'pendente_revisao')
          order by previous.ordinal limit 1;
          v_seen := found;
          if v_seen and v_previous->>'classificacao' = 'divergente' then
            v_classificacao := 'divergente';
            v_detalhe := 'O lote contem conteudos divergentes para o mesmo numero.';
            v_questao := null;
            v_bad := true;
            v_divergentes := v_divergentes + 1;
          elsif v_seen and public.banca_dna_questoes_equivalentes(
              v_previous->'item'->>'enunciado', v_previous->'item'->'alternativas', v_item
            ) then
            v_classificacao := 'duplicada_equivalente';
            v_detalhe := null;
            v_questao := null;
            v_duplicadas := v_duplicadas + 1;
          elsif v_seen then
            v_classificacao := 'divergente';
            v_detalhe := 'O lote contem conteudos divergentes para o mesmo numero.';
            v_questao := null;
            v_bad := true;
            v_divergentes := v_divergentes + 1;
          else
            v_classificacao := 'inserida';
            v_detalhe := null;
            v_questao := null;
          end if;
        end if;
      end if;
      v_preview := v_preview || jsonb_build_array(jsonb_build_object(
        'pagina_inicial', v_lote.pagina_inicial,
        'indice_item', v_indice,
        'numero', v_numero,
        'item', v_item,
        'classificacao', v_classificacao,
        'detalhe', v_detalhe,
        'questao_id', v_questao
      ));
    end loop;
  end loop;
  if v_total_paginas is null or v_proxima <> v_total_paginas + 1 or v_total = 0 then
    v_bad := true;
    if v_total = 0 then
      v_detalhe := 'Nenhuma questao objetiva foi extraida.';
    else
      raise exception 'Faltam paginas' using errcode = '22023';
    end if;
  end if;

  if v_bad then
    for v_entry in select value from jsonb_array_elements(v_preview) loop
      v_classificacao := v_entry->>'classificacao';
      v_questao := nullif(v_entry->>'questao_id', '')::uuid;
      if v_classificacao = 'inserida' or (
        v_classificacao = 'duplicada_equivalente' and v_questao is null
      ) then
        v_classificacao := 'pendente_revisao';
        v_questao := null;
      end if;
      insert into public.banca_dna_questoes_proveniencia
        (tarefa_id, execucao_id, pagina_inicial, indice_item, prova_id, numero_questao,
         questao_id, documento_id, documento_versao, documento_sha256, classificacao, detalhe)
      values
        (p_tarefa, p_execucao, (v_entry->>'pagina_inicial')::integer,
         (v_entry->>'indice_item')::integer, v_prova,
         nullif(v_entry->>'numero', '')::integer, v_questao, v_documento.documento_id,
         v_documento.documento_versao, v_documento.documento_sha256,
         v_classificacao, coalesce(v_entry->>'detalhe', 'A conclusao exige revisao humana.'));
    end loop;
    insert into public.banca_dna_tarefa_revisoes_documentais
      (tarefa_id, execucao_id, documento_id, codigo, motivo, criado_por, origem)
    values
      (p_tarefa, p_execucao, v_documento.documento_id, 'EXTRACTION_REVIEW_REQUIRED',
       'A extracao contem questoes invalidas, divergentes ou incompletas.',
       null, 'worker')
    on conflict (tarefa_id, documento_id, codigo) do nothing;
    update public.banca_dna_tarefas set status = 'failed', execucao_id = null, lease_ate = null,
      ultimo_erro = 'EXTRACTION_REVIEW_REQUIRED', concluido_em = clock_timestamp()
    where id = p_tarefa;
    insert into public.banca_dna_tarefa_auditoria
      (tarefa_id, status_anterior, status_novo, tentativa, execucao_id, erro)
    values (p_tarefa, 'processing', 'failed', v_tarefa.tentativas, p_execucao,
      'EXTRACTION_REVIEW_REQUIRED');
    return jsonb_build_object(
      'status', 'review_required', 'taskId', p_tarefa,
      'totalExtracted', v_total, 'invalid', v_invalidas, 'divergent', v_divergentes
    );
  end if;

  v_inseridas := 0;
  v_duplicadas := 0;
  for v_entry in select value from jsonb_array_elements(v_preview) loop
    v_item := v_entry->'item';
    v_numero := (v_entry->>'numero')::integer;
    v_classificacao := v_entry->>'classificacao';
    v_detalhe := v_entry->>'detalhe';
    v_questao := nullif(v_entry->>'questao_id', '')::uuid;
    if v_classificacao = 'inserida' then
      v_questao := null;
      insert into public.banca_questoes_historicas
        (prova_historica_id, numero_questao, disciplina, assunto, enunciado, alternativas, pagina, revisada)
      values
        (v_prova, v_numero, nullif(trim(v_item->>'disciplina'), ''),
         nullif(trim(v_item->>'assunto'), ''), trim(v_item->>'enunciado'),
         v_item->'alternativas', (v_item->'origem'->>'pagina')::integer, false)
      on conflict (prova_historica_id, numero_questao) do nothing
      returning id into v_questao;
      if v_questao is null then
        select * into v_existente from public.banca_questoes_historicas q
        where q.prova_historica_id = v_prova and q.numero_questao = v_numero
        for update;
        if not found or not coalesce(public.banca_dna_questoes_equivalentes(
          v_existente.enunciado, v_existente.alternativas, v_item
          ), false) then
          raise exception 'Questao mudou durante a conclusao; revisao necessaria' using errcode = '40001';
        end if;
        v_classificacao := 'duplicada_equivalente';
        v_questao := v_existente.id;
      else
        v_inseridas := v_inseridas + 1;
      end if;
    else
      select * into v_existente from public.banca_questoes_historicas q
      where q.prova_historica_id = v_prova and q.numero_questao = v_numero
      for update;
      if not found or not coalesce(public.banca_dna_questoes_equivalentes(
        v_existente.enunciado, v_existente.alternativas, v_item
      ), false) then
        raise exception 'Questao equivalente mudou durante a conclusao' using errcode = '40001';
      end if;
      v_questao := v_existente.id;
      v_classificacao := 'duplicada_equivalente';
    end if;
    if v_classificacao = 'duplicada_equivalente' then
      v_duplicadas := v_duplicadas + 1;
    end if;
    insert into public.banca_dna_questoes_proveniencia
      (tarefa_id, execucao_id, pagina_inicial, indice_item, prova_id, numero_questao,
       questao_id, documento_id, documento_versao, documento_sha256, classificacao, detalhe)
    values
      (p_tarefa, p_execucao, (v_entry->>'pagina_inicial')::integer,
       (v_entry->>'indice_item')::integer, v_prova, v_numero, v_questao,
       v_documento.documento_id, v_documento.documento_versao, v_documento.documento_sha256,
       v_classificacao, v_detalhe);
  end loop;

  insert into public.banca_dna_extracoes_concluidas
    (tarefa_id, execucao_id, documento_id, total_paginas, questoes_inseridas,
     total_extraidas, duplicadas_equivalentes, invalidas, divergentes, classificacao_validada)
  values
    (p_tarefa, p_execucao, v_documento.documento_id, v_total_paginas, v_inseridas,
     v_total, v_duplicadas, 0, 0, true);
  perform public.banca_dna_finalizar_tarefa(p_tarefa, p_execucao, null);
  return jsonb_build_object(
    'status', 'completed', 'taskId', p_tarefa, 'inserted', v_inseridas,
    'totalExtracted', v_total, 'duplicatesEquivalent', v_duplicadas
  );
end;
$$;

create function public.banca_dna_listar_proveniencia(
  p_prova uuid, p_documento uuid default null
)
returns table(
  tarefa_id uuid, execucao_id uuid, prova_id uuid, numero_questao integer,
  questao_id uuid, documento_id uuid, documento_versao integer,
  documento_sha256 text, classificacao text, detalhe text, persistida_em timestamptz
)
language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
begin
  perform public.banca_dna_exigir_admin();
  if p_prova is null then raise exception 'Prova obrigatoria' using errcode = '22023'; end if;
  return query
  select p.tarefa_id, p.execucao_id, p.prova_id, p.numero_questao, p.questao_id,
    p.documento_id, p.documento_versao, p.documento_sha256, p.classificacao,
    p.detalhe, p.persistida_em
  from public.banca_dna_questoes_proveniencia p
  where p.prova_id = p_prova and (p_documento is null or p.documento_id = p_documento)
  order by p.persistida_em, p.tarefa_id, p.numero_questao;
end;
$$;

revoke all on function public.banca_dna_normalizar_texto(text),
  public.banca_dna_questao_objetiva_valida(jsonb),
  public.banca_dna_questoes_equivalentes(text,jsonb,jsonb),
  public.banca_dna_listar_proveniencia(uuid,uuid)
  from public, anon, authenticated, service_role;
revoke all on function public.banca_dna_gravar_lote_prova(uuid,uuid,uuid,text,integer,integer,integer,text,jsonb),
  public.banca_dna_gravar_lote_prova_v2(uuid,uuid,uuid,text,integer,integer,integer,text,jsonb),
  public.banca_dna_concluir_prova(uuid,uuid)
  from public, anon, authenticated, service_role;
grant execute on function public.banca_dna_gravar_lote_prova_v2(uuid,uuid,uuid,text,integer,integer,integer,text,jsonb),
  public.banca_dna_concluir_prova(uuid,uuid)
  to service_role;
grant execute on function public.banca_dna_listar_proveniencia(uuid,uuid) to authenticated;
notify pgrst, 'reload schema';
