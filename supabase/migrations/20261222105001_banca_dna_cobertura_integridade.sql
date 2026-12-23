-- Bind each extraction to the immutable human inventory for its document
-- snapshot, then enforce that contract transactionally at completion.

alter table public.banca_dna_documental_auditoria
  drop constraint banca_dna_documental_auditoria_evento_check,
  add constraint banca_dna_documental_auditoria_evento_check
    check (evento in (
      'inventario_criado', 'inventario_substituido', 'confirmacao_criada',
      'confirmacao_revogada', 'revisao_exigida', 'documento_versao_criada',
      'documento_versao_ativada', 'documento_versao_revogada',
      'conflito_registrado', 'conflito_resolvido',
      'inventario_vinculado_tarefa', 'confirmacao_atestada_multipagina'
    ));

create table public.banca_dna_confirmacao_atestacoes (
  confirmacao_id uuid primary key
    references public.banca_dna_confirmacoes_formato(id) on delete restrict,
  multipagina_completa boolean not null,
  justificativa text not null
    check (length(trim(justificativa)) between 1 and 2000),
  atestado_por uuid not null references auth.users(id) on delete restrict,
  atestado_em timestamptz not null default clock_timestamp()
);

create table public.banca_dna_conflito_decisoes_integridade (
  conflito_id uuid primary key
    references public.banca_dna_conflitos_documentais(id) on delete restrict,
  inventario_id uuid not null,
  numero integer not null,
  confirmacao_ids_aceitas uuid[] not null
    check (cardinality(confirmacao_ids_aceitas) between 1 and 1000),
  confirmacao_ids_rejeitadas uuid[] not null default '{}'
    check (cardinality(confirmacao_ids_rejeitadas) between 0 and 1000),
  decidido_por uuid not null references auth.users(id) on delete restrict,
  decidido_em timestamptz not null default clock_timestamp(),
  foreign key (inventario_id, numero)
    references public.banca_dna_inventario_itens(inventario_id, numero) on delete restrict
);

alter table public.banca_dna_confirmacao_atestacoes enable row level security;
alter table public.banca_dna_conflito_decisoes_integridade enable row level security;
revoke all on public.banca_dna_confirmacao_atestacoes,
  public.banca_dna_conflito_decisoes_integridade
  from public, anon, authenticated, service_role;

create function public.banca_dna_integridade_proteger_registro()
returns trigger
language plpgsql
set search_path = pg_catalog, pg_temp
as $$
begin
  raise exception 'Registro documental de integridade e imutavel'
    using errcode = '23514';
end;
$$;

create trigger banca_dna_confirmacao_atestacao_immutavel
  before update or delete on public.banca_dna_confirmacao_atestacoes
  for each row execute function public.banca_dna_integridade_proteger_registro();
create trigger banca_dna_decisao_conflito_immutavel
  before update or delete on public.banca_dna_conflito_decisoes_integridade
  for each row execute function public.banca_dna_integridade_proteger_registro();
create trigger banca_dna_revogacao_documento_immutavel
  before update or delete on public.banca_dna_documento_revogacoes
  for each row execute function public.banca_dna_integridade_proteger_registro();

create function public.banca_dna_bloquear_reativacao_revogada()
returns trigger
language plpgsql
security definer
set search_path = pg_catalog, pg_temp
as $$
begin
  if new.corrente and exists (
    select 1 from public.banca_dna_documento_revogacoes r
    where r.documento_id = new.id
  ) then
    raise exception 'Versao documental revogada nao pode ser reativada'
      using errcode = '23514';
  end if;
  return new;
end;
$$;

create trigger banca_dna_documento_nao_reativar_revogado
  before update of corrente on public.banca_dna_documentos
  for each row execute function public.banca_dna_bloquear_reativacao_revogada();

create or replace function public.banca_dna_proteger_snapshot_tarefa()
returns trigger
language plpgsql
set search_path = pg_catalog, pg_temp
as $$
begin
  if tg_op = 'UPDATE'
      and old.inventario_id is null
      and new.inventario_id is not null
      and (new.tarefa_id, new.prova_id, new.tipo, new.documento_id,
           new.documento_versao, new.documento_sha256, new.caminho_privado,
           new.tamanho_bytes, new.criado_em)
          is not distinct from
          (old.tarefa_id, old.prova_id, old.tipo, old.documento_id,
           old.documento_versao, old.documento_sha256, old.caminho_privado,
           old.tamanho_bytes, old.criado_em)
      and new.tipo = 'prova'
      and exists (
        select 1
        from public.banca_dna_inventarios i
        join public.banca_dna_documentos d on d.id = i.documento_id
        where i.id = new.inventario_id
          and i.prova_id = new.prova_id
          and i.documento_id = new.documento_id
          and i.documento_versao = new.documento_versao
          and i.documento_sha256 = new.documento_sha256
          and d.prova_id = new.prova_id
          and d.tipo = 'prova'
          and d.versao = new.documento_versao
          and d.sha256 = new.documento_sha256
          and not exists (
            select 1 from public.banca_dna_documento_revogacoes r
            where r.documento_id = d.id
          )
      ) then
    return new;
  end if;
  raise exception 'Snapshot documental de tarefa e imutavel'
    using errcode = '23514';
end;
$$;

create function public.banca_dna_vincular_inventario_tarefa()
returns trigger
language plpgsql
security definer
set search_path = pg_catalog, pg_temp
as $$
begin
  update public.banca_dna_tarefa_documentos s
  set inventario_id = new.id
  from public.banca_dna_tarefas t
  where s.tarefa_id = t.id
    and s.prova_id = new.prova_id
    and s.tipo = 'prova'
    and s.documento_id = new.documento_id
    and s.documento_versao = new.documento_versao
    and s.documento_sha256 = new.documento_sha256
    and s.inventario_id is null
    and t.prova_id = new.prova_id
    and t.operacao = 'extrair_prova'
    and t.status in ('pending', 'processing');
  return new;
end;
$$;

create trigger banca_dna_inventario_vincular_tarefa
  after insert on public.banca_dna_inventarios
  for each row execute function public.banca_dna_vincular_inventario_tarefa();

create function public.banca_dna_auditar_vinculo_inventario_tarefa()
returns trigger
language plpgsql
security definer
set search_path = pg_catalog, pg_temp
as $$
declare
  v_inventario public.banca_dna_inventarios%rowtype;
begin
  if old.inventario_id is null and new.inventario_id is not null then
    select * into v_inventario
    from public.banca_dna_inventarios
    where id = new.inventario_id;
    insert into public.banca_dna_documental_auditoria
      (inventario_id, documento_id, evento, administrador_id, detalhes)
    values
      (v_inventario.id, new.documento_id, 'inventario_vinculado_tarefa',
       v_inventario.confirmado_por,
       jsonb_build_object('tarefa_id', new.tarefa_id, 'documento_versao', new.documento_versao));
  end if;
  return new;
end;
$$;

create trigger banca_dna_tarefa_inventario_auditar
  after update of inventario_id on public.banca_dna_tarefa_documentos
  for each row execute function public.banca_dna_auditar_vinculo_inventario_tarefa();

-- Deterministic backfill for active tasks. A missing matching inventory stays
-- NULL and is deliberately a completion blocker until one is registered.
update public.banca_dna_tarefa_documentos s
set inventario_id = (
  select i.id
  from public.banca_dna_inventarios i
  where i.prova_id = s.prova_id
    and i.documento_id = s.documento_id
    and i.documento_versao = s.documento_versao
    and i.documento_sha256 = s.documento_sha256
    and not exists (
      select 1 from public.banca_dna_documento_revogacoes r
      where r.documento_id = i.documento_id
    )
  order by i.confirmado_em desc, i.id desc
  limit 1
)
where s.tipo = 'prova'
  and s.inventario_id is null
  and exists (
    select 1
    from public.banca_dna_tarefas t
    where t.id = s.tarefa_id
      and t.prova_id = s.prova_id
      and t.operacao = 'extrair_prova'
      and t.status in ('pending', 'processing')
  )
  and exists (
    select 1 from public.banca_dna_inventarios i
    where i.prova_id = s.prova_id
      and i.documento_id = s.documento_id
      and i.documento_versao = s.documento_versao
      and i.documento_sha256 = s.documento_sha256
      and not exists (
        select 1 from public.banca_dna_documento_revogacoes r
        where r.documento_id = i.documento_id
      )
  );

create function public.banca_dna_atestar_confirmacao_multipagina(
  p_confirmacao uuid, p_completude_atestada boolean, p_justificativa text
) returns void
language plpgsql
security definer
set search_path = pg_catalog, pg_temp
as $$
declare
  v_admin uuid := public.banca_dna_exigir_admin();
  v_prova uuid;
  v_inventario uuid;
  v_confirmacao public.banca_dna_confirmacoes_formato%rowtype;
begin
  if p_completude_atestada is distinct from true
      or length(coalesce(trim(p_justificativa), '')) not between 1 and 2000 then
    raise exception 'Atestacao humana de completude obrigatoria'
      using errcode = '22023';
  end if;
  select i.prova_id into v_prova
  from public.banca_dna_confirmacoes_formato c
  join public.banca_dna_inventarios i on i.id = c.inventario_id
  where c.id = p_confirmacao;
  if not found then
    raise exception 'Confirmacao documental nao encontrada' using errcode = 'P0002';
  end if;
  perform 1 from public.banca_provas_historicas where id = v_prova for update;
  select c.* into v_confirmacao
  from public.banca_dna_confirmacoes_formato c
  where c.id = p_confirmacao
  for update;
  if not found or v_confirmacao.estado <> 'active' then
    raise exception 'Confirmacao documental nao esta ativa' using errcode = '23514';
  end if;
  v_inventario := v_confirmacao.inventario_id;
  perform 1 from public.banca_dna_inventarios where id = v_inventario for update;
  if v_confirmacao.pagina_inicial = v_confirmacao.pagina_final
      and (select count(distinct e.pagina_pdf)
        from public.banca_dna_confirmacao_evidencias e
        where e.confirmacao_id = p_confirmacao) <= 1 then
    raise exception 'Atestacao multipagina nao se aplica a esta confirmacao'
      using errcode = '22023';
  end if;
  insert into public.banca_dna_confirmacao_atestacoes
    (confirmacao_id, multipagina_completa, justificativa, atestado_por)
  values (p_confirmacao, true, trim(p_justificativa), v_admin)
  on conflict (confirmacao_id) do nothing;
  if not exists (
    select 1 from public.banca_dna_confirmacao_atestacoes a
    where a.confirmacao_id = p_confirmacao
      and a.multipagina_completa
      and a.atestado_por = v_admin
  ) then
    raise exception 'Atestacao existente e imutavel; revogue a confirmacao e refaca-a'
      using errcode = '23514';
  end if;
  insert into public.banca_dna_documental_auditoria
    (inventario_id, documento_id, confirmacao_id, evento, administrador_id, justificativa)
  select v_inventario, i.documento_id, p_confirmacao,
    'confirmacao_atestada_multipagina', v_admin, trim(p_justificativa)
  from public.banca_dna_inventarios i
  where i.id = v_inventario
    and not exists (
      select 1 from public.banca_dna_documental_auditoria a
      where a.inventario_id = v_inventario
        and a.confirmacao_id = p_confirmacao
        and a.evento = 'confirmacao_atestada_multipagina'
        and a.administrador_id = v_admin
    );
end;
$$;

create or replace function public.banca_dna_resolver_conflito(
  p_conflito uuid, p_decisao text, p_justificativa text, p_evidencia text
) returns uuid
language plpgsql
security definer
set search_path = pg_catalog, pg_temp
as $$
declare
  v_admin uuid := public.banca_dna_exigir_admin();
  v_inventario uuid;
  v_numero integer;
  v_prova uuid;
  v_resolucao uuid;
  v_json jsonb;
  v_ids uuid[];
  v_ids_rejeitadas uuid[];
  v_quantidade integer;
  v_quantidade_rejeitadas integer;
  v_candidatas integer;
begin
  select x.inventario_id, x.numero, i.prova_id
    into v_inventario, v_numero, v_prova
  from public.banca_dna_conflitos_documentais x
  join public.banca_dna_inventarios i on i.id = x.inventario_id
  where x.id = p_conflito;
  if not found then
    raise exception 'Conflito documental nao encontrado' using errcode = 'P0002';
  end if;
  if v_numero is null then
    raise exception 'Conflito global requer decisao estruturada por questao'
      using errcode = '22023';
  end if;
  perform 1 from public.banca_provas_historicas where id = v_prova for update;
  perform 1 from public.banca_dna_inventarios where id = v_inventario for update;
  perform 1 from public.banca_dna_conflitos_documentais
    where id = p_conflito and estado = 'open' for update;
  if not found then
    raise exception 'Conflito ja resolvido' using errcode = '23514';
  end if;
  if length(coalesce(trim(p_justificativa), '')) not between 1 and 2000
      or length(coalesce(trim(p_evidencia), '')) not between 1 and 4000 then
    raise exception 'Resolucao documental invalida' using errcode = '22023';
  end if;

  begin
    v_json := p_decisao::jsonb;
  exception when invalid_text_representation then
    raise exception 'Decisao deve identificar confirmacoes estruturadas'
      using errcode = '22023';
  end;
  if length(coalesce(p_decisao, '')) not between 2 and 100000
      or jsonb_typeof(v_json) is distinct from 'object'
      or v_json - array['aceitas', 'rejeitadas'] <> '{}'::jsonb
      or jsonb_typeof(v_json->'aceitas') is distinct from 'array'
      or jsonb_typeof(v_json->'rejeitadas') is distinct from 'array'
      or jsonb_array_length(v_json->'aceitas') not between 1 and 1000
      or jsonb_array_length(v_json->'rejeitadas') > 1000
      or exists (
        select 1
        from jsonb_array_elements(v_json->'aceitas' || v_json->'rejeitadas') e
        where jsonb_typeof(e) is distinct from 'string'
          or e #>> '{}' !~
            '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$'
      )
      or exists (
        select 1 from jsonb_array_elements(v_json->'aceitas') a
        join jsonb_array_elements(v_json->'rejeitadas') r
          on a #>> '{}' = r #>> '{}'
        where jsonb_typeof(a) = 'string' and jsonb_typeof(r) = 'string'
      ) then
    raise exception 'Decisao deve classificar confirmacoes como aceitas ou rejeitadas'
      using errcode = '22023';
  end if;
  select array_agg((e #>> '{}')::uuid order by (e #>> '{}')::uuid),
         count(*)
    into v_ids, v_quantidade
  from jsonb_array_elements(v_json->'aceitas') e;
  select array_agg((e #>> '{}')::uuid order by (e #>> '{}')::uuid),
         count(*)
    into v_ids_rejeitadas, v_quantidade_rejeitadas
  from jsonb_array_elements(v_json->'rejeitadas') e;
  if exists (
    select 1 from unnest(v_ids) selected(id)
    group by selected.id having count(*) > 1
  ) or exists (
    select 1 from unnest(coalesce(v_ids_rejeitadas, '{}'::uuid[])) selected(id)
    group by selected.id having count(*) > 1
  ) then
    raise exception 'Confirmacoes repetidas na decisao' using errcode = '22023';
  end if;
  select count(*) into v_candidatas
  from public.banca_dna_confirmacao_itens ci
  join public.banca_dna_confirmacoes_formato c on c.id = ci.confirmacao_id
  where ci.inventario_id = v_inventario
    and ci.numero = v_numero and c.estado = 'active';
  if cardinality(v_ids) <> v_quantidade
      or coalesce(cardinality(v_ids_rejeitadas), 0) <> coalesce(v_quantidade_rejeitadas, 0)
      or exists (
        select id from unnest(v_ids) accepted(id)
        intersect
        select id from unnest(coalesce(v_ids_rejeitadas, '{}'::uuid[])) rejected(id)
      )
      or coalesce(cardinality(v_ids), 0) + coalesce(cardinality(v_ids_rejeitadas), 0) <> v_candidatas
      or exists (
        select ci.confirmacao_id
        from public.banca_dna_confirmacao_itens ci
        join public.banca_dna_confirmacoes_formato c on c.id = ci.confirmacao_id
        where ci.inventario_id = v_inventario
          and ci.numero = v_numero and c.estado = 'active'
        except
        select id from unnest(v_ids || coalesce(v_ids_rejeitadas, '{}'::uuid[])) all_ids(id)
      )
      or exists (
        select id from unnest(v_ids || coalesce(v_ids_rejeitadas, '{}'::uuid[])) all_ids(id)
        except
        select ci.confirmacao_id
        from public.banca_dna_confirmacao_itens ci
        join public.banca_dna_confirmacoes_formato c on c.id = ci.confirmacao_id
        where ci.inventario_id = v_inventario
          and ci.numero = v_numero and c.estado = 'active'
      )
      or exists (
        select 1
        from unnest(v_ids) selected(id)
        where not exists (
          select 1
          from public.banca_dna_confirmacoes_formato c
          join public.banca_dna_confirmacao_itens ci on ci.confirmacao_id = c.id
          join public.banca_dna_inventarios i on i.id = c.inventario_id
          where c.id = selected.id
            and c.inventario_id = v_inventario
            and c.estado = 'active'
            and c.formato = 'multipla_escolha_ae'
            and c.documento_sha256 = i.documento_sha256
            and c.versao_regra = i.versao_regra
            and ci.numero = v_numero
        )
      )
      or exists (
        select 1 from unnest(v_ids) selected(id)
        join public.banca_dna_confirmacoes_formato c on c.id = selected.id
        where c.inventario_id <> v_inventario
          or c.formato <> 'multipla_escolha_ae'
          or c.documento_sha256 is distinct from (
            select i.documento_sha256 from public.banca_dna_inventarios i
            where i.id = v_inventario)
          or c.versao_regra is distinct from (
            select i.versao_regra from public.banca_dna_inventarios i
            where i.id = v_inventario)
      ) then
    raise exception 'Confirmacoes escolhidas nao formam cobertura compativel'
      using errcode = '22023';
  end if;
  if exists (
    select 1
    from public.banca_dna_conflitos_documentais x
    join public.banca_dna_conflito_decisoes_integridade d
      on d.conflito_id = x.id
    where x.inventario_id = v_inventario
      and x.numero = v_numero
      and (d.confirmacao_ids_aceitas is distinct from v_ids
        or d.confirmacao_ids_rejeitadas is distinct from
          coalesce(v_ids_rejeitadas, '{}'::uuid[]))
  ) then
    raise exception 'Conflitos da questao devem usar a mesma decisao estruturada'
      using errcode = '23514';
  end if;

  insert into public.banca_dna_conflito_decisoes_integridade
    (conflito_id, inventario_id, numero, confirmacao_ids_aceitas,
     confirmacao_ids_rejeitadas, decidido_por)
  values (p_conflito, v_inventario, v_numero, v_ids,
    coalesce(v_ids_rejeitadas, '{}'::uuid[]), v_admin);
  insert into public.banca_dna_resolucoes_conflito
    (conflito_id, decisao, justificativa, evidencia, resolvido_por)
  values (p_conflito, 'confirmacoes_estruturadas', trim(p_justificativa),
    trim(p_evidencia), v_admin)
  returning id into v_resolucao;
  update public.banca_dna_conflitos_documentais
  set estado = 'resolved'
  where id = p_conflito;
  insert into public.banca_dna_documental_auditoria
    (inventario_id, evento, administrador_id, justificativa, detalhes)
  values (v_inventario, 'conflito_resolvido', v_admin, trim(p_justificativa),
    jsonb_build_object('conflito_id', p_conflito, 'resolucao_id', v_resolucao,
      'aceitas', to_jsonb(v_ids),
      'rejeitadas', to_jsonb(coalesce(v_ids_rejeitadas, '{}'::uuid[]))));
  return v_resolucao;
end;
$$;

-- Inventory creation and its audit event are serialized by the prova lock.
-- Missing or ambiguous creation events cannot establish an ordering.
create function public.banca_dna_inventario_integridade_valida(p_inventario uuid)
returns boolean
language sql
stable
security definer
set search_path = pg_catalog, pg_temp
as $$
  select coalesce((
    select
      not exists (
        select 1 from public.banca_dna_confirmacoes_formato c
        where c.inventario_id = i.id and c.estado <> 'active'
      )
      and not exists (
        select 1 from public.banca_dna_documental_auditoria a
        where a.inventario_id = i.id
          and a.evento in ('confirmacao_revogada', 'revisao_exigida')
      )
      and not exists (
        select 1 from public.banca_dna_inventarios outro
        where outro.id <> i.id
          and outro.prova_id = i.prova_id
          and outro.documento_id = i.documento_id
          and outro.documento_versao = i.documento_versao
          and outro.documento_sha256 = i.documento_sha256
          and not (
            (select count(*) from public.banca_dna_documental_auditoria a
             where a.inventario_id = i.id and a.evento = 'inventario_criado') = 1
            and (select count(*) from public.banca_dna_documental_auditoria a
             where a.inventario_id = outro.id and a.evento = 'inventario_criado') = 1
            and exists (
              select 1
              from public.banca_dna_documental_auditoria atual
              join public.banca_dna_documental_auditoria anterior
                on anterior.id < atual.id
              where atual.inventario_id = i.id and atual.evento = 'inventario_criado'
                and anterior.inventario_id = outro.id and anterior.evento = 'inventario_criado'
            )
          )
      )
      and (
        (i.estado = 'active' and not exists (
          select 1 from public.banca_dna_documental_auditoria a
          where a.inventario_id = i.id
            and a.evento in ('inventario_substituido', 'documento_versao_ativada')
        ))
        or (
          i.estado in ('review_required', 'superseded')
          and (select count(*)
            from public.banca_dna_documental_auditoria a
            where a.inventario_id = i.id
              and a.evento = 'documento_versao_ativada') = 1
          and exists (
            select 1
            from public.banca_dna_documental_auditoria a
            join public.banca_dna_documentos novo on novo.id = a.documento_id
            where a.inventario_id = i.id
              and a.evento = 'documento_versao_ativada'
              and a.detalhes->>'versao_anterior_id' = i.documento_id::text
              and a.detalhes->>'prova_id' = i.prova_id::text
              and a.detalhes->>'tipo' = 'prova'
              and novo.prova_id = i.prova_id
              and novo.tipo = 'prova'
              and novo.id <> i.documento_id
              and (
                (i.estado = 'review_required' and not exists (
                  select 1 from public.banca_dna_documental_auditoria s
                  where s.inventario_id = i.id and s.evento = 'inventario_substituido'
                ))
                or (i.estado = 'superseded' and
                  (select count(*) from public.banca_dna_documental_auditoria s
                   where s.inventario_id = i.id and s.evento = 'inventario_substituido') = 1
                  and exists (
                    select 1 from public.banca_dna_documental_auditoria s
                    where s.inventario_id = i.id
                      and s.evento = 'inventario_substituido' and s.id > a.id
                  ))
              )
          )
        )
      )
    from public.banca_dna_inventarios i
    where i.id = p_inventario
  ), false);
$$;

create function public.banca_dna_cobertura_numero_inventario_valida(
  p_inventario uuid, p_numero integer
) returns boolean
language plpgsql
security definer
set search_path = pg_catalog, pg_temp
as $$
declare
  v_inventario public.banca_dna_inventarios%rowtype;
  v_ids uuid[];
  v_ids_rejeitadas uuid[];
  v_conflitos integer;
  v_decisoes integer;
  v_parte text;
  v_total integer;
  v_minimo integer;
  v_maximo integer;
begin
  select * into v_inventario
  from public.banca_dna_inventarios
  where id = p_inventario;
  if not found
      or not public.banca_dna_inventario_integridade_valida(p_inventario)
      or not exists (
        select 1 from public.banca_dna_inventario_itens i
        where i.inventario_id = p_inventario and i.numero = p_numero
      )
      or not exists (
        select 1 from public.banca_dna_documentos d
        where d.id = v_inventario.documento_id
          and d.prova_id = v_inventario.prova_id
          and d.tipo = 'prova'
          and d.versao = v_inventario.documento_versao
          and d.sha256 = v_inventario.documento_sha256
      )
      or exists (
        select 1 from public.banca_dna_documento_revogacoes r
        where r.documento_id = v_inventario.documento_id
      ) then
    return false;
  end if;

  if exists (
    select 1 from public.banca_dna_conflitos_documentais x
    where x.inventario_id = p_inventario
      and x.numero is null
  ) then
    return false;
  end if;
  if exists (
    select 1 from public.banca_dna_conflitos_documentais x
    where x.inventario_id = p_inventario
      and x.numero = p_numero
      and x.estado = 'open'
  ) then
    return false;
  end if;
  select count(*) into v_conflitos
  from public.banca_dna_conflitos_documentais x
  where x.inventario_id = p_inventario and x.numero = p_numero;
  select count(*) into v_decisoes
  from public.banca_dna_conflitos_documentais x
  join public.banca_dna_conflito_decisoes_integridade d on d.conflito_id = x.id
  where x.inventario_id = p_inventario and x.numero = p_numero
    and x.estado = 'resolved';
  if v_conflitos <> v_decisoes then
    return false;
  end if;

  if v_conflitos > 0 then
    select d.confirmacao_ids_aceitas, d.confirmacao_ids_rejeitadas
      into v_ids, v_ids_rejeitadas
    from public.banca_dna_conflitos_documentais x
    join public.banca_dna_conflito_decisoes_integridade d on d.conflito_id = x.id
    where x.inventario_id = p_inventario and x.numero = p_numero
    order by x.id
    limit 1;
    if v_ids is null or exists (
      select 1
      from public.banca_dna_conflitos_documentais x
      join public.banca_dna_conflito_decisoes_integridade d on d.conflito_id = x.id
      where x.inventario_id = p_inventario and x.numero = p_numero
        and (d.confirmacao_ids_aceitas is distinct from v_ids
          or d.confirmacao_ids_rejeitadas is distinct from v_ids_rejeitadas)
    ) then
      return false;
    end if;
    if exists (
      select ci.confirmacao_id
      from public.banca_dna_confirmacao_itens ci
      join public.banca_dna_confirmacoes_formato c on c.id = ci.confirmacao_id
      where ci.inventario_id = p_inventario and ci.numero = p_numero
        and c.estado = 'active'
      except
      select selected.id
      from unnest(v_ids || v_ids_rejeitadas) selected(id)
    ) or exists (
      select selected.id
      from unnest(v_ids || v_ids_rejeitadas) selected(id)
      except
      select ci.confirmacao_id
      from public.banca_dna_confirmacao_itens ci
      join public.banca_dna_confirmacoes_formato c on c.id = ci.confirmacao_id
      where ci.inventario_id = p_inventario and ci.numero = p_numero
        and c.estado = 'active'
    ) then
      return false;
    end if;
  else
    select array_agg(c.id order by c.id) into v_ids
    from public.banca_dna_confirmacao_itens ci
    join public.banca_dna_confirmacoes_formato c on c.id = ci.confirmacao_id
    where ci.inventario_id = p_inventario and ci.numero = p_numero
      and c.estado = 'active';
    if coalesce(cardinality(v_ids), 0) > 1 then
      return false;
    end if;
  end if;
  if coalesce(cardinality(v_ids), 0) = 0 then
    return false;
  end if;

  if exists (
    select 1
    from unnest(v_ids) selected(id)
    where not exists (
      select 1
      from public.banca_dna_confirmacoes_formato c
      join public.banca_dna_confirmacao_itens ci on ci.confirmacao_id = c.id
      where c.id = selected.id
        and c.inventario_id = p_inventario
        and c.estado = 'active'
        and c.formato = 'multipla_escolha_ae'
        and c.documento_sha256 = v_inventario.documento_sha256
        and c.versao_regra = v_inventario.versao_regra
        and ci.inventario_id = p_inventario
        and ci.numero = p_numero
    )
  ) then
    return false;
  end if;

  if exists (
    select 1
    from public.banca_dna_confirmacoes_formato c
    where c.id = any(v_ids)
      and (c.pagina_inicial <> c.pagina_final
        or (select count(distinct e.pagina_pdf)
          from public.banca_dna_confirmacao_evidencias e
          where e.confirmacao_id = c.id and e.numero = p_numero) > 1)
      and not exists (
        select 1 from public.banca_dna_confirmacao_atestacoes a
        where a.confirmacao_id = c.id and a.multipagina_completa
      )
  ) then
    return false;
  end if;

  if exists (
    select 1
    from public.banca_dna_confirmacao_evidencias e
    where e.confirmacao_id = any(v_ids) and e.numero = p_numero
    group by e.parte, e.fragmento
    having count(distinct (e.pagina_pdf, e.pagina_impressa, e.trecho)) > 1
  ) then
    return false;
  end if;

  for v_parte in
    select p.parte from unnest(array[
      'enunciado', 'alternativa_A', 'alternativa_B',
      'alternativa_C', 'alternativa_D', 'alternativa_E'
    ]) p(parte)
    union
    select e.parte
    from public.banca_dna_confirmacao_evidencias e
    where e.confirmacao_id = any(v_ids) and e.numero = p_numero
  loop
    select count(distinct e.fragmento), min(e.fragmento), max(e.fragmento)
      into v_total, v_minimo, v_maximo
    from public.banca_dna_confirmacao_evidencias e
    where e.confirmacao_id = any(v_ids)
      and e.numero = p_numero
      and e.parte = v_parte;
    if coalesce(v_total, 0) = 0 or v_minimo <> 1 or v_maximo <> v_total then
      return false;
    end if;
  end loop;
  return true;
end;
$$;

create or replace function public.banca_dna_cobertura_inventario(p_inventario uuid)
returns table(numero integer, estado text)
language plpgsql
stable
security definer
set search_path = pg_catalog, pg_temp
as $$
declare
  v_admin uuid := public.banca_dna_exigir_admin();
  v_inventario public.banca_dna_inventarios%rowtype;
  v_documento_valido boolean;
begin
  select * into v_inventario
  from public.banca_dna_inventarios
  where id = p_inventario;
  if not found then
    return;
  end if;
  select exists (
    select 1 from public.banca_dna_documentos d
    where d.id = v_inventario.documento_id
      and d.prova_id = v_inventario.prova_id
      and d.tipo = 'prova'
      and d.versao = v_inventario.documento_versao
      and d.sha256 = v_inventario.documento_sha256
      and not exists (
        select 1 from public.banca_dna_documento_revogacoes r
        where r.documento_id = d.id
      )
  ) into v_documento_valido;
  return query
  select i.numero,
    case
      when not v_documento_valido then 'documento_divergente'
      when exists (
        select 1 from public.banca_dna_conflitos_documentais x
        where x.inventario_id = p_inventario
          and (x.numero is null or x.numero = i.numero)
          and x.estado = 'open'
      ) then 'conflitante'
      when not public.banca_dna_inventario_integridade_valida(p_inventario)
        then 'review_required'
      when not public.banca_dna_cobertura_numero_inventario_valida(p_inventario, i.numero)
        then case when exists (
          select 1 from public.banca_dna_conflitos_documentais x
          where x.inventario_id = p_inventario
            and (x.numero is null or x.numero = i.numero)
        ) then 'conflitante'
        when not exists (
          select 1
          from public.banca_dna_confirmacao_itens ci
          join public.banca_dna_confirmacoes_formato c
            on c.id = ci.confirmacao_id and c.inventario_id = ci.inventario_id
          where ci.inventario_id = p_inventario and ci.numero = i.numero
            and c.estado = 'active'
        ) then 'sem_cobertura'
        else 'review_required' end
      else 'coberta'
    end
  from public.banca_dna_inventario_itens i
  where i.inventario_id = p_inventario
  order by i.numero;
end;
$$;

create function public.banca_dna_cobertura_completa_interna(p_inventario uuid)
returns boolean
language plpgsql
security definer
set search_path = pg_catalog, pg_temp
as $$
declare
  v_quantidade integer;
  v_declarada integer;
  v_completa boolean;
begin
  select count(*), i.quantidade_declarada,
      coalesce(bool_and(
        public.banca_dna_cobertura_numero_inventario_valida(i.id, item.numero)
      ), false)
    into v_quantidade, v_declarada, v_completa
  from public.banca_dna_inventarios i
  left join public.banca_dna_inventario_itens item on item.inventario_id = i.id
  where i.id = p_inventario
  group by i.quantidade_declarada;
  return coalesce(v_quantidade = v_declarada and v_completa, false);
end;
$$;

create or replace function public.banca_dna_cobertura_completa(p_inventario uuid)
returns boolean
language plpgsql
stable
security definer
set search_path = pg_catalog, pg_temp
as $$
declare
  v_admin uuid := public.banca_dna_exigir_admin();
begin
  return public.banca_dna_cobertura_completa_interna(p_inventario);
end;
$$;

create function public.banca_dna_exigir_integridade_conclusao()
returns trigger
language plpgsql
security definer
set search_path = pg_catalog, pg_temp
as $$
declare
  v_prova uuid;
  v_tarefa public.banca_dna_tarefas%rowtype;
  v_snapshot public.banca_dna_tarefa_documentos%rowtype;
  v_total integer;
  v_distintos integer;
  v_inseridas integer;
  v_duplicadas integer;
begin
  select prova_id into v_prova
  from public.banca_dna_tarefas
  where id = new.tarefa_id;
  if not found then
    raise exception 'Tarefa da extracao nao encontrada' using errcode = 'P0002';
  end if;
  perform 1 from public.banca_provas_historicas where id = v_prova for update;
  select * into v_tarefa
  from public.banca_dna_tarefas
  where id = new.tarefa_id
  for update;
  if v_tarefa.operacao <> 'extrair_prova'
      or v_tarefa.status <> 'processing'
      or v_tarefa.execucao_id is distinct from new.execucao_id
      or v_tarefa.lease_ate <= clock_timestamp() then
    raise exception 'Reserva invalida ou expirada' using errcode = '55000';
  end if;
  if new.classificacao_validada is distinct from true
      or new.total_extraidas < 1
      or new.invalidas <> 0
      or new.divergentes <> 0
      or new.total_extraidas <> new.questoes_inseridas
        + new.duplicadas_equivalentes + new.invalidas + new.divergentes then
    raise exception 'Classificacao incompleta ou requer revisao humana'
      using errcode = '23514';
  end if;

  select * into v_snapshot
  from public.banca_dna_tarefa_documentos s
  where s.tarefa_id = new.tarefa_id and s.tipo = 'prova'
  for update;
  if not found or v_snapshot.inventario_id is null then
    raise exception 'Inventario humano do snapshot ainda nao vinculado'
      using errcode = '23514';
  end if;
  perform 1 from public.banca_dna_documentos d
  where d.id = v_snapshot.documento_id
    and d.prova_id = v_snapshot.prova_id
    and d.tipo = 'prova'
    and d.versao = v_snapshot.documento_versao
    and d.sha256 = v_snapshot.documento_sha256
    and d.caminho_privado = v_snapshot.caminho_privado
    and d.tamanho_bytes = v_snapshot.tamanho_bytes
  for update;
  if not found or exists (
    select 1 from public.banca_dna_documento_revogacoes r
    where r.documento_id = v_snapshot.documento_id
  ) then
    raise exception 'Snapshot documental revogado ou divergente'
      using errcode = '40001';
  end if;
  perform 1 from public.banca_dna_inventarios i
  where i.id = v_snapshot.inventario_id
    and i.prova_id = v_snapshot.prova_id
    and i.documento_id = v_snapshot.documento_id
    and i.documento_versao = v_snapshot.documento_versao
    and i.documento_sha256 = v_snapshot.documento_sha256
  for update;
  if not found then
    raise exception 'Inventario nao corresponde ao snapshot da tarefa'
      using errcode = '23514';
  end if;

  if not public.banca_dna_cobertura_completa_interna(v_snapshot.inventario_id) then
    raise exception 'Cobertura humana do inventario incompleta ou conflitante'
      using errcode = '23514';
  end if;
  select count(*), count(distinct p.numero_questao),
      count(*) filter (where p.classificacao = 'inserida'),
      count(*) filter (where p.classificacao = 'duplicada_equivalente')
    into v_total, v_distintos, v_inseridas, v_duplicadas
  from public.banca_dna_questoes_proveniencia p
  where p.tarefa_id = new.tarefa_id
    and p.execucao_id = new.execucao_id
    and p.prova_id = v_snapshot.prova_id
    and p.documento_id = v_snapshot.documento_id
    and p.documento_versao = v_snapshot.documento_versao
    and p.documento_sha256 = v_snapshot.documento_sha256
    and p.classificacao in ('inserida', 'duplicada_equivalente');
  if v_total <> new.total_extraidas
      or v_distintos <> v_total
      or v_inseridas <> new.questoes_inseridas
      or v_duplicadas <> new.duplicadas_equivalentes
      or exists (
        select 1
        from public.banca_dna_questoes_proveniencia p
        where p.tarefa_id = new.tarefa_id
          and p.execucao_id = new.execucao_id
          and (p.prova_id <> v_snapshot.prova_id
            or p.documento_id <> v_snapshot.documento_id
            or p.documento_versao <> v_snapshot.documento_versao
            or p.documento_sha256 <> v_snapshot.documento_sha256
            or p.classificacao not in ('inserida', 'duplicada_equivalente')
            or p.numero_questao is null)
      )
      or exists (
        select i.numero from public.banca_dna_inventario_itens i
        where i.inventario_id = v_snapshot.inventario_id
        except
        select p.numero_questao from public.banca_dna_questoes_proveniencia p
        where p.tarefa_id = new.tarefa_id and p.execucao_id = new.execucao_id
      )
      or exists (
        select p.numero_questao from public.banca_dna_questoes_proveniencia p
        where p.tarefa_id = new.tarefa_id and p.execucao_id = new.execucao_id
        except
        select i.numero from public.banca_dna_inventario_itens i
        where i.inventario_id = v_snapshot.inventario_id
      ) then
    raise exception 'Numeros extraidos devem coincidir sem repeticao com o inventario'
      using errcode = '23514';
  end if;
  return new;
end;
$$;

create trigger banca_dna_conclusao_exige_integridade
  before insert on public.banca_dna_extracoes_concluidas
  for each row execute function public.banca_dna_exigir_integridade_conclusao();

revoke all on function public.banca_dna_integridade_proteger_registro(),
  public.banca_dna_bloquear_reativacao_revogada(),
  public.banca_dna_proteger_snapshot_tarefa(),
  public.banca_dna_vincular_inventario_tarefa(),
  public.banca_dna_auditar_vinculo_inventario_tarefa(),
  public.banca_dna_inventario_integridade_valida(uuid),
  public.banca_dna_cobertura_numero_inventario_valida(uuid, integer),
  public.banca_dna_cobertura_completa_interna(uuid),
  public.banca_dna_exigir_integridade_conclusao()
  from public, anon, authenticated, service_role;
revoke all on function public.banca_dna_atestar_confirmacao_multipagina(uuid, boolean, text),
  public.banca_dna_resolver_conflito(uuid, text, text, text)
  from public, anon, authenticated, service_role;
grant execute on function public.banca_dna_atestar_confirmacao_multipagina(uuid, boolean, text),
  public.banca_dna_resolver_conflito(uuid, text, text, text)
  to authenticated;

notify pgrst, 'reload schema';
