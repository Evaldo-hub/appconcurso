-- Decisoes humanas sao anexadas; conflitos e decisoes anteriores permanecem historicos.
create table public.banca_dna_conflito_revisoes (
  id uuid primary key default gen_random_uuid(),
  conflito_id uuid not null references public.banca_dna_conflitos_documentais(id) on delete restrict,
  versao integer not null check (versao > 0),
  anterior_id uuid references public.banca_dna_conflito_revisoes(id) on delete restrict,
  resolucao_anterior_id uuid references public.banca_dna_resolucoes_conflito(id) on delete restrict,
  inventario_id uuid not null references public.banca_dna_inventarios(id) on delete restrict,
  decidido_por uuid not null references auth.users(id) on delete restrict,
  justificativa text not null check (length(trim(justificativa)) between 1 and 2000 and justificativa ~ '[^[:space:]]'),
  evidencia text not null check (length(trim(evidencia)) between 1 and 4000 and evidencia ~ '[^[:space:]]'),
  criado_em timestamptz not null default clock_timestamp(),
  unique (conflito_id, versao),
  unique (id, inventario_id),
  check ((versao = 1) = (anterior_id is null)),
  check (versao = 1 or resolucao_anterior_id is null)
);

create table public.banca_dna_conflito_revisao_itens (
  revisao_id uuid not null,
  inventario_id uuid not null,
  numero integer not null,
  aceitas uuid[] not null check (cardinality(aceitas) between 1 and 1000),
  rejeitadas uuid[] not null check (cardinality(rejeitadas) between 0 and 1000),
  primary key (revisao_id, numero),
  foreign key (revisao_id, inventario_id)
    references public.banca_dna_conflito_revisoes(id, inventario_id) on delete restrict,
  foreign key (inventario_id, numero)
    references public.banca_dna_inventario_itens(inventario_id, numero) on delete restrict
);

alter table public.banca_dna_conflito_revisoes enable row level security;
alter table public.banca_dna_conflito_revisao_itens enable row level security;
revoke all on public.banca_dna_conflito_revisoes, public.banca_dna_conflito_revisao_itens
  from public, anon, authenticated, service_role;
create trigger banca_dna_conflito_revisao_imutavel
  before update or delete on public.banca_dna_conflito_revisoes
  for each row execute function public.banca_dna_integridade_proteger_registro();
create trigger banca_dna_conflito_revisao_item_imutavel
  before update or delete on public.banca_dna_conflito_revisao_itens
  for each row execute function public.banca_dna_integridade_proteger_registro();

-- A decisao global atesta separadamente todas as questoes do inventario.
-- O token anterior e a ultima revisao, a resolucao historica, ou NULL se aberto.
create function public.banca_dna_revisar_conflito(
  p_conflito uuid, p_anterior uuid, p_questoes jsonb,
  p_justificativa text, p_evidencia text
) returns uuid
language plpgsql security definer set search_path = pg_catalog, pg_temp
as $$
declare
  v_admin uuid := public.banca_dna_exigir_admin();
  v_prova uuid;
  v_conflito public.banca_dna_conflitos_documentais%rowtype;
  v_ultima uuid;
  v_historica uuid;
  v_versao integer;
  v_id uuid;
  v_item jsonb;
  v_numero integer;
  v_aceitas uuid[];
  v_rejeitadas uuid[];
begin
  select i.prova_id into v_prova
  from public.banca_dna_conflitos_documentais x
  join public.banca_dna_inventarios i on i.id = x.inventario_id
  where x.id = p_conflito;
  if not found then raise exception 'Conflito nao encontrado' using errcode = 'P0002'; end if;
  perform 1 from public.banca_provas_historicas where id = v_prova for update;
  select * into v_conflito from public.banca_dna_conflitos_documentais
  where id = p_conflito;
  if not found then raise exception 'Conflito nao encontrado' using errcode = 'P0002'; end if;
  perform 1 from public.banca_dna_inventarios where id = v_conflito.inventario_id for update;
  select * into v_conflito from public.banca_dna_conflitos_documentais
  where id = p_conflito for update;
  if not found then raise exception 'Conflito nao encontrado' using errcode = 'P0002'; end if;
  if exists (
    select 1 from public.banca_dna_inventarios i
    join public.banca_dna_documento_revogacoes r on r.documento_id = i.documento_id
    where i.id = v_conflito.inventario_id
  ) then raise exception 'Documento revogado' using errcode = '23514'; end if;
  select id, versao into v_ultima, v_versao from public.banca_dna_conflito_revisoes
  where conflito_id = p_conflito order by versao desc limit 1;
  select id into v_historica from public.banca_dna_resolucoes_conflito
  where conflito_id = p_conflito;
  if p_anterior is distinct from coalesce(v_ultima, v_historica) then
    raise exception 'Revisao mudou; atualize antes de decidir' using errcode = '40001';
  end if;
  if (v_conflito.estado = 'resolved' and v_historica is null)
      or (v_conflito.estado = 'open' and (v_historica is not null or v_ultima is not null)) then
    raise exception 'Historico de resolucao inconsistente' using errcode = '23514';
  end if;
  if length(coalesce(trim(p_justificativa), '')) not between 1 and 2000
      or coalesce(p_justificativa, '') !~ '[^[:space:]]'
      or length(coalesce(trim(p_evidencia), '')) not between 1 and 4000
      or coalesce(p_evidencia, '') !~ '[^[:space:]]'
      or jsonb_typeof(p_questoes) is distinct from 'array' then
    raise exception 'Decisao e evidencia humana obrigatorias' using errcode = '22023';
  end if;
  if jsonb_array_length(p_questoes) not between 1 and 10000
      or jsonb_array_length(p_questoes) <> (
        select count(*) from public.banca_dna_inventario_itens i
        where i.inventario_id = v_conflito.inventario_id
          and (v_conflito.numero is null or i.numero = v_conflito.numero)
      ) then raise exception 'Escopo de questoes incompleto' using errcode = '22023'; end if;

  insert into public.banca_dna_conflito_revisoes
    (conflito_id, versao, anterior_id, resolucao_anterior_id, inventario_id, decidido_por, justificativa, evidencia)
  values (p_conflito, coalesce(v_versao, 0) + 1, v_ultima,
    case when v_ultima is null then v_historica end,
    v_conflito.inventario_id, v_admin, trim(p_justificativa), trim(p_evidencia))
  returning id into v_id;
  for v_item in select value from jsonb_array_elements(p_questoes) loop
    if jsonb_typeof(v_item) is distinct from 'object'
        or v_item - array['numero','aceitas','rejeitadas'] <> '{}'::jsonb
        or coalesce(v_item->>'numero','') !~ '^[1-9][0-9]{0,6}$'
        or jsonb_typeof(v_item->'aceitas') is distinct from 'array'
        or jsonb_typeof(v_item->'rejeitadas') is distinct from 'array' then
      raise exception 'Item de decisao invalido' using errcode = '22023';
    end if;
    v_numero := (v_item->>'numero')::integer;
    if jsonb_array_length(v_item->'aceitas') not between 1 and 1000
        or jsonb_array_length(v_item->'rejeitadas') > 1000
        or not exists (
          select 1 from public.banca_dna_inventario_itens i
          where i.inventario_id = v_conflito.inventario_id and i.numero = v_numero
            and (v_conflito.numero is null or i.numero = v_conflito.numero)
        )
        or exists (
          select 1 from jsonb_array_elements((v_item->'aceitas') || (v_item->'rejeitadas')) e
          where jsonb_typeof(e) is distinct from 'string'
            or e #>> '{}' !~ '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$'
        ) then raise exception 'Confirmacoes invalidas' using errcode = '22023'; end if;
    select array_agg((e #>> '{}')::uuid order by (e #>> '{}')::uuid) into v_aceitas
    from jsonb_array_elements(v_item->'aceitas') e;
    select coalesce(array_agg((e #>> '{}')::uuid order by (e #>> '{}')::uuid), '{}'::uuid[])
    into v_rejeitadas from jsonb_array_elements(v_item->'rejeitadas') e;
    if (select count(distinct id) from unnest(v_aceitas || v_rejeitadas) u(id))
        <> cardinality(v_aceitas) + cardinality(v_rejeitadas)
        or exists (
          select id from unnest(v_aceitas || v_rejeitadas) u(id)
          except
          select c.id from public.banca_dna_confirmacoes_formato c
          join public.banca_dna_confirmacao_itens ci on ci.confirmacao_id = c.id
          where c.inventario_id = v_conflito.inventario_id and ci.inventario_id = c.inventario_id
            and ci.numero = v_numero and c.estado = 'active'
        ) or exists (
          select c.id from public.banca_dna_confirmacoes_formato c
          join public.banca_dna_confirmacao_itens ci on ci.confirmacao_id = c.id
          where c.inventario_id = v_conflito.inventario_id and ci.inventario_id = c.inventario_id
            and ci.numero = v_numero and c.estado = 'active'
          except select id from unnest(v_aceitas || v_rejeitadas) u(id)
        ) or exists (
          select 1 from public.banca_dna_confirmacoes_formato c
          join public.banca_dna_inventarios i on i.id = c.inventario_id
          where c.id = any(v_aceitas)
            and (c.formato <> 'multipla_escolha_ae'
              or c.documento_sha256 is distinct from i.documento_sha256
              or c.versao_regra is distinct from i.versao_regra)
        ) then raise exception 'Decisao nao classifica confirmacoes ativas compativeis' using errcode = '23514'; end if;
    insert into public.banca_dna_conflito_revisao_itens
      (revisao_id, inventario_id, numero, aceitas, rejeitadas)
    values (v_id, v_conflito.inventario_id, v_numero, v_aceitas, v_rejeitadas);
  end loop;
  if v_conflito.estado = 'open' then
    insert into public.banca_dna_resolucoes_conflito
      (conflito_id, decisao, justificativa, evidencia, resolvido_por)
    values (p_conflito, 'revisao_estruturada', trim(p_justificativa), trim(p_evidencia), v_admin);
    update public.banca_dna_conflitos_documentais set estado = 'resolved' where id = p_conflito;
  end if;
  insert into public.banca_dna_documental_auditoria
    (inventario_id, evento, administrador_id, justificativa, detalhes)
  values (v_conflito.inventario_id, 'conflito_resolvido', v_admin, trim(p_justificativa),
    jsonb_build_object('conflito_id', p_conflito, 'revisao_id', v_id,
      'anterior_id', v_ultima, 'resolucao_historica_id', v_historica,
      'versao', coalesce(v_versao, 0) + 1, 'escopo_global', v_conflito.numero is null));
  return v_id;
end;
$$;

create or replace function public.banca_dna_cobertura_numero_inventario_valida(
  p_inventario uuid, p_numero integer
) returns boolean
language plpgsql security definer set search_path = pg_catalog, pg_temp
as $$
declare
  v_inventario public.banca_dna_inventarios%rowtype;
  v_conflito record;
  v_revisao uuid;
  v_aceitas uuid[];
  v_rejeitadas uuid[];
  v_atual_aceitas uuid[];
  v_atual_rejeitadas uuid[];
  v_parte text;
  v_total integer;
  v_minimo integer;
  v_maximo integer;
  v_tem_conflito boolean := false;
begin
  select * into v_inventario from public.banca_dna_inventarios where id = p_inventario;
  if not found or not public.banca_dna_inventario_integridade_valida(p_inventario)
      or not exists (
        select 1 from public.banca_dna_inventario_itens
        where inventario_id = p_inventario and numero = p_numero
      ) or not exists (
        select 1 from public.banca_dna_documentos d
        where d.id = v_inventario.documento_id and d.prova_id = v_inventario.prova_id
          and d.tipo = 'prova' and d.versao = v_inventario.documento_versao
          and d.sha256 = v_inventario.documento_sha256
      ) or exists (
        select 1 from public.banca_dna_documento_revogacoes r
        where r.documento_id = v_inventario.documento_id
      ) then return false; end if;

  for v_conflito in
    select * from public.banca_dna_conflitos_documentais
    where inventario_id = p_inventario and (numero is null or numero = p_numero)
    order by id
  loop
    v_tem_conflito := true;
    if v_conflito.estado <> 'resolved' then return false; end if;
    v_revisao := null;
    v_atual_aceitas := null;
    v_atual_rejeitadas := null;
    select r.id into v_revisao from public.banca_dna_conflito_revisoes r
    where r.conflito_id = v_conflito.id order by r.versao desc limit 1;
    if v_revisao is not null then
      if v_conflito.numero is null and (
        (select count(*) from public.banca_dna_conflito_revisao_itens
         where revisao_id = v_revisao) <>
        (select count(*) from public.banca_dna_inventario_itens
         where inventario_id = p_inventario)
        or exists (
          select 1 from public.banca_dna_conflito_revisao_itens ri
          where ri.revisao_id = v_revisao and (
            exists (
              select c.id from public.banca_dna_confirmacoes_formato c
              join public.banca_dna_confirmacao_itens ci on ci.confirmacao_id = c.id
              where ci.inventario_id = p_inventario and ci.numero = ri.numero and c.estado = 'active'
              except select id from unnest(ri.aceitas || ri.rejeitadas) u(id)
            ) or exists (
              select id from unnest(ri.aceitas || ri.rejeitadas) u(id)
              except
              select c.id from public.banca_dna_confirmacoes_formato c
              join public.banca_dna_confirmacao_itens ci on ci.confirmacao_id = c.id
              where ci.inventario_id = p_inventario and ci.numero = ri.numero and c.estado = 'active'
            )
          )
        )
      ) then return false; end if;
      select ri.aceitas, ri.rejeitadas into v_atual_aceitas, v_atual_rejeitadas
      from public.banca_dna_conflito_revisao_itens ri
      where ri.revisao_id = v_revisao and ri.inventario_id = p_inventario
        and ri.numero = p_numero;
    elsif v_conflito.numero is not null then
      select d.confirmacao_ids_aceitas, d.confirmacao_ids_rejeitadas
        into v_atual_aceitas, v_atual_rejeitadas
      from public.banca_dna_conflito_decisoes_integridade d
      where d.conflito_id = v_conflito.id and d.inventario_id = p_inventario
        and d.numero = p_numero;
    end if;
    if v_atual_aceitas is null or v_atual_rejeitadas is null
        or (v_aceitas is not null and
          (v_aceitas is distinct from v_atual_aceitas
           or v_rejeitadas is distinct from v_atual_rejeitadas)) then
      return false;
    end if;
    v_aceitas := v_atual_aceitas;
    v_rejeitadas := v_atual_rejeitadas;
  end loop;

  if v_tem_conflito then
    if exists (
      select c.id from public.banca_dna_confirmacoes_formato c
      join public.banca_dna_confirmacao_itens ci on ci.confirmacao_id = c.id
      where ci.inventario_id = p_inventario and ci.numero = p_numero and c.estado = 'active'
      except select id from unnest(v_aceitas || v_rejeitadas) u(id)
    ) or exists (
      select id from unnest(v_aceitas || v_rejeitadas) u(id)
      except
      select c.id from public.banca_dna_confirmacoes_formato c
      join public.banca_dna_confirmacao_itens ci on ci.confirmacao_id = c.id
      where ci.inventario_id = p_inventario and ci.numero = p_numero and c.estado = 'active'
    ) then return false; end if;
  else
    select array_agg(c.id order by c.id) into v_aceitas
    from public.banca_dna_confirmacao_itens ci
    join public.banca_dna_confirmacoes_formato c on c.id = ci.confirmacao_id
    where ci.inventario_id = p_inventario and ci.numero = p_numero and c.estado = 'active';
    if coalesce(cardinality(v_aceitas), 0) > 1 then return false; end if;
  end if;
  if coalesce(cardinality(v_aceitas), 0) = 0 then return false; end if;
  if exists (
    select 1 from unnest(v_aceitas) selected(id)
    where not exists (
      select 1 from public.banca_dna_confirmacoes_formato c
      join public.banca_dna_confirmacao_itens ci on ci.confirmacao_id = c.id
      where c.id = selected.id and c.inventario_id = p_inventario and c.estado = 'active'
        and c.formato = 'multipla_escolha_ae'
        and c.documento_sha256 = v_inventario.documento_sha256
        and c.versao_regra = v_inventario.versao_regra
        and ci.inventario_id = p_inventario and ci.numero = p_numero
    )
  ) then return false; end if;
  if exists (
    select 1 from public.banca_dna_confirmacoes_formato c
    where c.id = any(v_aceitas)
      and (c.pagina_inicial <> c.pagina_final or (
        select count(distinct e.pagina_pdf) from public.banca_dna_confirmacao_evidencias e
        where e.confirmacao_id = c.id and e.numero = p_numero
      ) > 1)
      and not exists (
        select 1 from public.banca_dna_confirmacao_atestacoes a
        where a.confirmacao_id = c.id and a.multipagina_completa
      )
  ) then return false; end if;
  if exists (
    select 1 from public.banca_dna_confirmacao_evidencias e
    where e.confirmacao_id = any(v_aceitas) and e.numero = p_numero
    group by e.parte, e.fragmento
    having count(distinct (e.pagina_pdf, e.pagina_impressa, e.trecho)) > 1
  ) then return false; end if;
  for v_parte in
    select p.parte from unnest(array[
      'enunciado', 'alternativa_A', 'alternativa_B', 'alternativa_C', 'alternativa_D', 'alternativa_E'
    ]) p(parte)
    union
    select e.parte from public.banca_dna_confirmacao_evidencias e
    where e.confirmacao_id = any(v_aceitas) and e.numero = p_numero
  loop
    select count(distinct e.fragmento), min(e.fragmento), max(e.fragmento)
      into v_total, v_minimo, v_maximo
    from public.banca_dna_confirmacao_evidencias e
    where e.confirmacao_id = any(v_aceitas) and e.numero = p_numero and e.parte = v_parte;
    if coalesce(v_total, 0) = 0 or v_minimo <> 1 or v_maximo <> v_total then return false; end if;
  end loop;
  return true;
end;
$$;

create function public.banca_dna_token_revisao_conflito(p_conflito uuid)
returns uuid
language plpgsql stable security definer set search_path = pg_catalog, pg_temp
as $$
declare
  v_admin uuid := public.banca_dna_exigir_admin();
  v_token uuid;
begin
  if not exists (select 1 from public.banca_dna_conflitos_documentais where id = p_conflito) then
    raise exception 'Conflito nao encontrado' using errcode = 'P0002';
  end if;
  select coalesce(
    (select r.id from public.banca_dna_conflito_revisoes r
     where r.conflito_id = p_conflito order by r.versao desc limit 1),
    (select r.id from public.banca_dna_resolucoes_conflito r where r.conflito_id = p_conflito)
  ) into v_token;
  return v_token;
end;
$$;

create function public.banca_dna_listar_revisoes_conflito(p_conflito uuid)
returns table (
  id uuid, versao integer, anterior_id uuid, resolucao_anterior_id uuid,
  decidido_por uuid, criado_em timestamptz,
  justificativa text, evidencia text, questoes jsonb
)
language plpgsql stable security definer set search_path = pg_catalog, pg_temp
as $$
declare
  v_admin uuid := public.banca_dna_exigir_admin();
begin
  return query
  select r.id, r.versao, r.anterior_id, r.resolucao_anterior_id, r.decidido_por, r.criado_em,
    r.justificativa, r.evidencia,
    coalesce((select jsonb_agg(jsonb_build_object(
      'numero', i.numero, 'aceitas', i.aceitas, 'rejeitadas', i.rejeitadas
    ) order by i.numero) from public.banca_dna_conflito_revisao_itens i
    where i.revisao_id = r.id), '[]'::jsonb)
  from public.banca_dna_conflito_revisoes r
  where r.conflito_id = p_conflito order by r.versao;
end;
$$;

revoke all on function public.banca_dna_revisar_conflito(uuid, uuid, jsonb, text, text)
  from public, anon, authenticated, service_role;
grant execute on function public.banca_dna_revisar_conflito(uuid, uuid, jsonb, text, text)
  to authenticated;
revoke all on function public.banca_dna_listar_revisoes_conflito(uuid)
  from public, anon, authenticated, service_role;
grant execute on function public.banca_dna_listar_revisoes_conflito(uuid)
  to authenticated;
revoke all on function public.banca_dna_token_revisao_conflito(uuid)
  from public, anon, authenticated, service_role;
grant execute on function public.banca_dna_token_revisao_conflito(uuid) to authenticated;
notify pgrst, 'reload schema';
