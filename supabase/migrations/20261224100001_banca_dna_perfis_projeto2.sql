-- DNA das Bancas: estrutura de perfis para o projeto 2 (emnyaxagtlnhuejdyyvd).
-- Reproduz o contrato final de banca_perfis e banca_perfil_auditoria validado
-- no ambiente de homologacao, com ajustes de privilegio descritos abaixo.
-- Nao aplicar sem autorizacao explicita.

create table public.banca_perfis (
  id uuid primary key default gen_random_uuid(),
  banca text not null check (length(trim(banca)) > 0),
  disciplina text,
  area_cargo text,
  periodo_inicio integer check (periodo_inicio is null or periodo_inicio between 1900 and 2200),
  periodo_fim integer check (periodo_fim is null or periodo_fim between 1900 and 2200),
  versao integer not null default 1 check (versao > 0),
  perfil jsonb not null check (jsonb_typeof(perfil) = 'object'),
  quantidade_questoes integer not null default 0 check (quantidade_questoes >= 0),
  status text not null default 'pending_review' check (status in ('processing','pending_review','approved','rejected')),
  aprovado_por uuid references auth.users(id) on delete set null,
  aprovado_em timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  check (periodo_inicio is null or periodo_fim is null or periodo_inicio <= periodo_fim),
  check ((status = 'approved') = (aprovado_por is not null and aprovado_em is not null))
);

create index idx_banca_perfis_aprovados on public.banca_perfis (banca, disciplina, area_cargo, versao desc) where status = 'approved';

-- Uma unica versao aprovada por escopo; a troca e feita em transacao (banca_dna_revisar).
create unique index uq_banca_perfil_escopo_aprovado on public.banca_perfis
  (lower(trim(banca)), coalesce(lower(trim(disciplina)), ''), coalesce(lower(trim(area_cargo)), ''))
  where status = 'approved';

create unique index uq_banca_perfil_escopo_versao on public.banca_perfis
  (lower(trim(banca)), coalesce(lower(trim(disciplina)), ''), coalesce(lower(trim(area_cargo)), ''), versao);

create or replace function public.banca_dna_immutable_profile()
returns trigger
language plpgsql
set search_path = pg_catalog, pg_temp
as $$
begin
  if (new.banca, new.disciplina, new.area_cargo, new.periodo_inicio, new.periodo_fim,
      new.versao, new.perfil, new.quantidade_questoes, new.created_at)
     is distinct from
     (old.banca, old.disciplina, old.area_cargo, old.periodo_inicio, old.periodo_fim,
      old.versao, old.perfil, old.quantidade_questoes, old.created_at) then
    raise exception 'O conteudo de um perfil existente e imutavel' using errcode = '23514';
  end if;
  return new;
end;
$$;

create trigger banca_dna_immutable before update on public.banca_perfis
  for each row execute function public.banca_dna_immutable_profile();

create table public.banca_perfil_auditoria (
  id bigint generated always as identity primary key,
  perfil_id uuid not null references public.banca_perfis(id) on delete restrict,
  status_anterior text,
  status_novo text not null,
  administrador_id uuid references auth.users(id) on delete restrict,
  justificativa text,
  created_at timestamptz not null default now()
);

create or replace function public.banca_dna_auditoria_bloquear_alteracao()
returns trigger
language plpgsql
set search_path = pg_catalog, pg_temp
as $$
begin
  raise exception 'Registro de auditoria do DNA das Bancas e imutavel (% em %)', tg_op, tg_table_name
    using errcode = '23514';
end;
$$;

create trigger banca_perfil_auditoria_imutavel before delete or update on public.banca_perfil_auditoria
  for each row execute function public.banca_dna_auditoria_bloquear_alteracao();
create trigger banca_perfil_auditoria_sem_truncate before truncate on public.banca_perfil_auditoria
  for each statement execute function public.banca_dna_auditoria_bloquear_alteracao();

alter table public.banca_perfis enable row level security;
alter table public.banca_perfil_auditoria enable row level security;

-- Sem acesso direto do cliente. service_role nao recebe DELETE nem TRUNCATE em banca_perfis
-- (o homologacao concede; aqui removido para que perfis so mudem por funcoes auditadas).
revoke all on public.banca_perfis from public, anon, authenticated, service_role;
grant select, insert, update on public.banca_perfis to service_role;
revoke all on public.banca_perfil_auditoria from public, anon, authenticated, service_role;
grant select, insert on public.banca_perfil_auditoria to service_role;
revoke all on sequence public.banca_perfil_auditoria_id_seq from public, anon, authenticated, service_role;
grant usage, select on sequence public.banca_perfil_auditoria_id_seq to service_role;

create or replace function public.banca_dna_exigir_admin()
returns uuid
language plpgsql
stable security definer
set search_path = pg_catalog, pg_temp
as $$
declare
  v_admin uuid := auth.uid();
begin
  if v_admin is null or not exists (
    select 1 from public.administradores a where a.usuario_id = v_admin
  ) then
    raise exception 'Acesso administrativo necessario' using errcode = '42501';
  end if;
  return v_admin;
end;
$$;

create or replace function public.banca_dna_salvar_candidato(p_perfil jsonb)
returns uuid
language plpgsql
security definer
set search_path = pg_catalog, pg_temp
as $$
declare
  v_admin constant uuid := public.banca_dna_exigir_admin();
  v_banca text := trim(p_perfil->>'banca');
  v_disciplina text := trim(p_perfil->'por_disciplina'->0->>'nome');
  v_area text := trim(p_perfil->'por_area_profissional'->0->>'nome');
  v_version integer;
  v_id uuid;
begin
  if p_perfil->>'status' is distinct from 'pending_review'
     or p_perfil->>'versao_algoritmo' is distinct from 'banca-dna-estatistico-v1'
     or nullif(v_banca, '') is null or nullif(v_disciplina, '') is null or nullif(v_area, '') is null
     or jsonb_typeof(p_perfil->'por_disciplina') is distinct from 'array'
     or jsonb_typeof(p_perfil->'por_area_profissional') is distinct from 'array'
     or jsonb_array_length(p_perfil->'por_disciplina') <> 1
     or jsonb_array_length(p_perfil->'por_area_profissional') <> 1
     or jsonb_typeof(p_perfil->'proveniencia'->'registros') is distinct from 'array'
     or coalesce((p_perfil->>'quantidade_questoes')::integer, 0) < 1
     or jsonb_array_length(p_perfil->'proveniencia'->'registros') <> coalesce((p_perfil->>'quantidade_questoes')::integer, 0)
     or p_perfil->>'periodo_inicio' is null or p_perfil->>'periodo_fim' is null then
    raise exception 'Candidato invalido' using errcode = '22023';
  end if;
  perform pg_advisory_xact_lock(hashtextextended(jsonb_build_array(lower(v_banca), lower(v_disciplina), lower(v_area))::text, 0));
  select coalesce(max(versao), 0) + 1 into v_version from public.banca_perfis
    where lower(trim(banca)) = lower(v_banca)
      and coalesce(lower(trim(disciplina)), '') = lower(v_disciplina)
      and coalesce(lower(trim(area_cargo)), '') = lower(v_area);
  insert into public.banca_perfis (banca, disciplina, area_cargo, periodo_inicio, periodo_fim, versao, perfil, quantidade_questoes, status)
  values (v_banca, v_disciplina, v_area, (p_perfil->>'periodo_inicio')::integer, (p_perfil->>'periodo_fim')::integer,
    v_version, p_perfil, (p_perfil->>'quantidade_questoes')::integer, 'pending_review')
  returning id into v_id;
  insert into public.banca_perfil_auditoria (perfil_id, status_anterior, status_novo, administrador_id)
    values (v_id, null, 'pending_review', v_admin);
  return v_id;
end;
$$;

create or replace function public.banca_dna_revisar(p_id uuid, p_decisao text, p_justificativa text)
returns void
language plpgsql
security definer
set search_path = pg_catalog, pg_temp
as $$
declare
  v_admin constant uuid := public.banca_dna_exigir_admin();
  v_perfil public.banca_perfis%rowtype;
  v_anterior public.banca_perfis%rowtype;
begin
  if p_decisao not in ('approved', 'rejected') or p_decisao is null
     or length(coalesce(trim(p_justificativa), '')) > 2000
     or (p_decisao = 'rejected' and nullif(trim(p_justificativa), '') is null) then
    raise exception 'Decisao ou justificativa invalida' using errcode = '22023';
  end if;
  select * into v_perfil from public.banca_perfis where id = p_id;
  if not found then raise exception 'Perfil nao encontrado' using errcode = 'P0002'; end if;
  perform pg_advisory_xact_lock(hashtextextended(jsonb_build_array(lower(trim(v_perfil.banca)), coalesce(lower(trim(v_perfil.disciplina)), ''), coalesce(lower(trim(v_perfil.area_cargo)), ''))::text, 0));
  select * into v_perfil from public.banca_perfis where id = p_id for update;
  if v_perfil.status <> 'pending_review' then
    raise exception 'Perfil nao esta pendente' using errcode = '23514';
  end if;
  if p_decisao = 'approved' then
    if v_perfil.perfil->>'versao_algoritmo' is distinct from 'banca-dna-estatistico-v1'
       or v_perfil.perfil->>'status' is distinct from 'pending_review'
       or v_perfil.quantidade_questoes < 1
       or jsonb_typeof(v_perfil.perfil->'proveniencia'->'registros') is distinct from 'array'
       or jsonb_array_length(v_perfil.perfil->'proveniencia'->'registros') <> v_perfil.quantidade_questoes then
      raise exception 'Perfil invalido' using errcode = '23514';
    end if;
    select * into v_anterior from public.banca_perfis
      where lower(trim(banca)) = lower(trim(v_perfil.banca))
        and coalesce(lower(trim(disciplina)), '') = coalesce(lower(trim(v_perfil.disciplina)), '')
        and coalesce(lower(trim(area_cargo)), '') = coalesce(lower(trim(v_perfil.area_cargo)), '')
        and status = 'approved' for update;
    if found then
      if v_anterior.versao >= v_perfil.versao then
        raise exception 'Versao mais recente ja aprovada' using errcode = '23514';
      end if;
      update public.banca_perfis set status = 'rejected', aprovado_por = null, aprovado_em = null, updated_at = now()
        where id = v_anterior.id;
      insert into public.banca_perfil_auditoria (perfil_id, status_anterior, status_novo, administrador_id, justificativa)
        values (v_anterior.id, 'approved', 'rejected', v_admin, 'Substituido pela versao ' || v_perfil.versao);
    end if;
  end if;
  update public.banca_perfis set status = p_decisao,
    aprovado_por = case when p_decisao = 'approved' then v_admin else null end,
    aprovado_em = case when p_decisao = 'approved' then now() else null end, updated_at = now()
    where id = p_id;
  insert into public.banca_perfil_auditoria (perfil_id, status_anterior, status_novo, administrador_id, justificativa)
    values (p_id, 'pending_review', p_decisao, v_admin, nullif(trim(p_justificativa), ''));
end;
$$;

revoke all on function public.banca_dna_immutable_profile() from public, anon, authenticated;
revoke all on function public.banca_dna_auditoria_bloquear_alteracao() from public, anon, authenticated;
revoke all on function public.banca_dna_exigir_admin() from public, anon, authenticated, service_role;
revoke all on function public.banca_dna_salvar_candidato(jsonb) from public, anon, service_role;
revoke all on function public.banca_dna_revisar(uuid, text, text) from public, anon, service_role;
grant execute on function public.banca_dna_salvar_candidato(jsonb) to authenticated;
grant execute on function public.banca_dna_revisar(uuid, text, text) to authenticated;

notify pgrst, 'reload schema';
