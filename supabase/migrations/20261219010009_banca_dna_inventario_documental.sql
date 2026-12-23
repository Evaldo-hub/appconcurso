-- Modelo documental isolado. Nao altera a fila, o worker ou a conclusao.
create table public.banca_dna_inventarios (
  id uuid primary key default gen_random_uuid(),
  prova_id uuid not null references public.banca_provas_historicas(id) on delete restrict,
  documento_id uuid not null references public.banca_dna_documentos(id) on delete restrict,
  documento_sha256 text not null check (documento_sha256 ~ '^[0-9a-f]{64}$'),
  identificacao text not null check (length(trim(identificacao)) between 1 and 1000),
  fonte_url text not null check (fonte_url ~ '^https://' and length(fonte_url) <= 2000),
  total_paginas integer not null check (total_paginas between 1 and 1000),
  quantidade_declarada integer not null check (quantidade_declarada between 1 and 10000),
  evidencia_pagina integer not null check (evidencia_pagina between 1 and total_paginas),
  evidencia text not null check (length(trim(evidencia)) between 1 and 4000 and evidencia ~ '[^[:space:]]'),
  versao_regra text not null check (length(trim(versao_regra)) between 1 and 100),
  confirmado_por uuid not null references auth.users(id) on delete restrict,
  confirmado_em timestamptz not null default clock_timestamp(),
  estado text not null default 'active' check (estado in ('active', 'review_required', 'superseded'))
);
create unique index banca_dna_inventario_atual on public.banca_dna_inventarios (prova_id)
  where estado in ('active', 'review_required');
create table public.banca_dna_inventario_itens (
  inventario_id uuid not null references public.banca_dna_inventarios(id) on delete restrict,
  numero integer not null check (numero between 1 and 1000000),
  primary key (inventario_id, numero)
);
create table public.banca_dna_inventario_exclusoes (
  id uuid primary key default gen_random_uuid(),
  inventario_id uuid not null references public.banca_dna_inventarios(id) on delete restrict,
  tipo text not null check (length(trim(tipo)) between 1 and 100),
  descricao text not null check (length(trim(descricao)) between 1 and 1000),
  pagina_inicial integer not null check (pagina_inicial between 1 and 1000),
  pagina_final integer not null check (pagina_final between pagina_inicial and 1000)
);
create table public.banca_dna_confirmacoes_formato (
  id uuid primary key default gen_random_uuid(),
  inventario_id uuid not null references public.banca_dna_inventarios(id) on delete restrict,
  documento_sha256 text not null check (documento_sha256 ~ '^[0-9a-f]{64}$'),
  modalidade text not null check (modalidade in ('documento', 'paginas', 'questao')),
  pagina_inicial integer not null check (pagina_inicial between 1 and 1000),
  pagina_final integer not null check (pagina_final between pagina_inicial and 1000),
  evidencia_pagina integer not null check (evidencia_pagina between 1 and 1000),
  evidencia text not null check (length(trim(evidencia)) between 1 and 4000 and evidencia ~ '[^[:space:]]'),
  formato text not null check (formato in ('multipla_escolha_ae', 'outro', 'desconhecido')),
  versao_regra text not null check (length(trim(versao_regra)) between 1 and 100),
  confirmado_por uuid not null references auth.users(id) on delete restrict,
  confirmado_em timestamptz not null default clock_timestamp(),
  estado text not null default 'active' check (estado in ('active', 'revoked')),
  unique (id, inventario_id)
);
create table public.banca_dna_confirmacao_itens (
  confirmacao_id uuid not null,
  inventario_id uuid not null,
  numero integer not null,
  primary key (confirmacao_id, numero),
  foreign key (confirmacao_id, inventario_id)
    references public.banca_dna_confirmacoes_formato(id, inventario_id) on delete restrict,
  foreign key (inventario_id, numero)
    references public.banca_dna_inventario_itens(inventario_id, numero) on delete restrict
);
create index banca_dna_confirmacao_por_questao on public.banca_dna_confirmacao_itens (inventario_id, numero);
create table public.banca_dna_documental_auditoria (
  id bigint generated always as identity primary key,
  inventario_id uuid not null references public.banca_dna_inventarios(id) on delete restrict,
  confirmacao_id uuid references public.banca_dna_confirmacoes_formato(id) on delete restrict,
  evento text not null check (evento in ('inventario_criado', 'inventario_substituido', 'confirmacao_criada', 'confirmacao_revogada', 'revisao_exigida')),
  administrador_id uuid not null references auth.users(id) on delete restrict,
  justificativa text,
  criado_em timestamptz not null default clock_timestamp()
);

alter table public.banca_dna_inventarios enable row level security;
alter table public.banca_dna_inventario_itens enable row level security;
alter table public.banca_dna_inventario_exclusoes enable row level security;
alter table public.banca_dna_confirmacoes_formato enable row level security;
alter table public.banca_dna_confirmacao_itens enable row level security;
alter table public.banca_dna_documental_auditoria enable row level security;
revoke all on public.banca_dna_inventarios, public.banca_dna_inventario_itens,
  public.banca_dna_inventario_exclusoes, public.banca_dna_confirmacoes_formato,
  public.banca_dna_confirmacao_itens, public.banca_dna_documental_auditoria from public, anon, authenticated, service_role;
revoke all on sequence public.banca_dna_documental_auditoria_id_seq from public, anon, authenticated, service_role;
grant select on public.banca_dna_inventarios, public.banca_dna_inventario_itens,
  public.banca_dna_inventario_exclusoes, public.banca_dna_confirmacoes_formato,
  public.banca_dna_confirmacao_itens, public.banca_dna_documental_auditoria to service_role;

-- Somente backend autorizado pode fornecer p_admin; nunca encaminhar identidade do navegador.
create function public.banca_dna_registrar_inventario(
  p_admin uuid, p_documento uuid, p_sha256 text, p_identificacao text, p_fonte_url text,
  p_total_paginas integer, p_quantidade integer, p_numeros integer[], p_evidencia_pagina integer,
  p_evidencia text, p_regra text, p_exclusoes jsonb
) returns uuid language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare
  v_documento public.banca_dna_documentos%rowtype;
  v_anterior uuid;
  v_id uuid;
  v_exclusao jsonb;
begin
  if not exists (select 1 from public.administradores where usuario_id = p_admin) then
    raise exception 'Acesso administrativo necessario' using errcode = '42501';
  end if;
  select * into v_documento from public.banca_dna_documentos where id = p_documento;
  if not found or v_documento.tipo <> 'prova' or v_documento.sha256 is distinct from p_sha256 then
    raise exception 'Documento ou hash invalido' using errcode = '22023';
  end if;
  perform 1 from public.banca_provas_historicas where id = v_documento.prova_id for update;
  if p_numeros is null or p_quantidade is null or p_quantidade not between 1 and 10000
      or cardinality(p_numeros) <> p_quantidade
      or exists (select 1 from unnest(p_numeros) n where n is null or n not between 1 and 1000000)
      or (select count(distinct n) from unnest(p_numeros) n) <> p_quantidade
      or p_total_paginas is null or p_total_paginas not between 1 and 1000
      or p_evidencia_pagina is null or p_evidencia_pagina not between 1 and p_total_paginas
      or length(coalesce(trim(p_identificacao), '')) not between 1 and 1000
      or coalesce(p_fonte_url, '') !~ '^https://[^[:space:]/?#]+' or p_fonte_url ~ '[[:space:]]' or length(p_fonte_url) > 2000
      or length(coalesce(trim(p_evidencia), '')) not between 1 and 4000 or p_evidencia !~ '[^[:space:]]'
      or length(coalesce(trim(p_regra), '')) not between 1 and 100
      or jsonb_typeof(p_exclusoes) is distinct from 'array' or jsonb_array_length(p_exclusoes) > 100 then
    raise exception 'Inventario invalido' using errcode = '22023';
  end if;
  for v_exclusao in select value from jsonb_array_elements(p_exclusoes) loop
    if jsonb_typeof(v_exclusao) <> 'object'
        or length(coalesce(trim(v_exclusao->>'tipo'), '')) not between 1 and 100
        or length(coalesce(trim(v_exclusao->>'descricao'), '')) not between 1 and 1000
        or coalesce(v_exclusao->>'pagina_inicial', '') !~ '^[1-9][0-9]{0,3}$'
        or coalesce(v_exclusao->>'pagina_final', '') !~ '^[1-9][0-9]{0,3}$'
        or (v_exclusao->>'pagina_inicial')::integer > (v_exclusao->>'pagina_final')::integer
        or (v_exclusao->>'pagina_final')::integer > p_total_paginas then
      raise exception 'Exclusao invalida' using errcode = '22023';
    end if;
  end loop;
  select id into v_anterior from public.banca_dna_inventarios
    where prova_id = v_documento.prova_id and estado in ('active', 'review_required') for update;
  if found then
    update public.banca_dna_inventarios set estado = 'superseded' where id = v_anterior;
    insert into public.banca_dna_documental_auditoria (inventario_id, evento, administrador_id)
      values (v_anterior, 'inventario_substituido', p_admin);
  end if;
  insert into public.banca_dna_inventarios
    (prova_id, documento_id, documento_sha256, identificacao, fonte_url, total_paginas,
     quantidade_declarada, evidencia_pagina, evidencia, versao_regra, confirmado_por)
    values (v_documento.prova_id, p_documento, p_sha256, trim(p_identificacao), trim(p_fonte_url),
      p_total_paginas, p_quantidade, p_evidencia_pagina, trim(p_evidencia), trim(p_regra), p_admin)
    returning id into v_id;
  insert into public.banca_dna_inventario_itens (inventario_id, numero)
    select v_id, n from unnest(p_numeros) n;
  insert into public.banca_dna_inventario_exclusoes (inventario_id, tipo, descricao, pagina_inicial, pagina_final)
    select v_id, trim(e->>'tipo'), trim(e->>'descricao'),
      (e->>'pagina_inicial')::integer, (e->>'pagina_final')::integer from jsonb_array_elements(p_exclusoes) e;
  insert into public.banca_dna_documental_auditoria (inventario_id, evento, administrador_id)
    values (v_id, 'inventario_criado', p_admin);
  return v_id;
end;
$$;

create function public.banca_dna_confirmar_formato(
  p_admin uuid, p_inventario uuid, p_sha256 text, p_modalidade text, p_numeros integer[],
  p_pagina_inicial integer, p_pagina_final integer, p_evidencia_pagina integer,
  p_evidencia text, p_formato text, p_regra text
) returns uuid language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare
  v_inventario public.banca_dna_inventarios%rowtype;
  v_prova uuid;
  v_id uuid;
begin
  if not exists (select 1 from public.administradores where usuario_id = p_admin) then
    raise exception 'Acesso administrativo necessario' using errcode = '42501';
  end if;
  select prova_id into v_prova from public.banca_dna_inventarios where id = p_inventario;
  if not found then raise exception 'Inventario nao encontrado' using errcode = 'P0002'; end if;
  perform 1 from public.banca_provas_historicas where id = v_prova for update;
  select * into v_inventario from public.banca_dna_inventarios where id = p_inventario for update;
  if not found or v_inventario.estado <> 'active' or v_inventario.documento_sha256 is distinct from p_sha256
      or not exists (select 1 from public.banca_dna_documentos d where d.id = v_inventario.documento_id
        and d.prova_id = v_inventario.prova_id and d.tipo = 'prova' and d.sha256 = p_sha256) then
    raise exception 'Inventario ou documento invalido' using errcode = '22023';
  end if;
  if p_modalidade is null or p_modalidade not in ('documento', 'paginas', 'questao')
      or p_formato is null or p_formato not in ('multipla_escolha_ae', 'outro', 'desconhecido')
      or p_numeros is null or cardinality(p_numeros) < 1 or cardinality(p_numeros) > 10000
      or (select count(distinct n) from unnest(p_numeros) n) <> cardinality(p_numeros)
      or exists (select 1 from unnest(p_numeros) n where n is null or not exists
        (select 1 from public.banca_dna_inventario_itens i where i.inventario_id = p_inventario and i.numero = n))
      or (p_modalidade = 'questao' and cardinality(p_numeros) <> 1)
      or p_pagina_inicial is null or p_pagina_final is null or p_pagina_inicial < 1
      or p_pagina_final < p_pagina_inicial or p_pagina_final > v_inventario.total_paginas
      or p_evidencia_pagina is null or p_evidencia_pagina not between 1 and v_inventario.total_paginas
      or length(coalesce(trim(p_evidencia), '')) not between 1 and 4000 or p_evidencia !~ '[^[:space:]]'
      or length(coalesce(trim(p_regra), '')) not between 1 and 100
      or p_regra is distinct from v_inventario.versao_regra then
    raise exception 'Confirmacao invalida' using errcode = '22023';
  end if;
  insert into public.banca_dna_confirmacoes_formato
    (inventario_id, documento_sha256, modalidade, pagina_inicial, pagina_final, evidencia_pagina,
     evidencia, formato, versao_regra, confirmado_por)
    values (p_inventario, p_sha256, p_modalidade, p_pagina_inicial, p_pagina_final,
      p_evidencia_pagina, trim(p_evidencia), p_formato, p_regra, p_admin) returning id into v_id;
  insert into public.banca_dna_confirmacao_itens (confirmacao_id, inventario_id, numero)
    select v_id, p_inventario, n from unnest(p_numeros) n;
  insert into public.banca_dna_documental_auditoria (inventario_id, confirmacao_id, evento, administrador_id)
    values (p_inventario, v_id, 'confirmacao_criada', p_admin);
  return v_id;
end;
$$;

create function public.banca_dna_revogar_confirmacao(p_admin uuid, p_confirmacao uuid, p_justificativa text)
returns void language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare v_inventario uuid; v_prova uuid; v_atual uuid;
begin
  if not exists (select 1 from public.administradores where usuario_id = p_admin) then
    raise exception 'Acesso administrativo necessario' using errcode = '42501';
  end if;
  if length(coalesce(trim(p_justificativa), '')) not between 1 and 2000 then
    raise exception 'Justificativa obrigatoria' using errcode = '22023';
  end if;
  select inventario_id into v_inventario from public.banca_dna_confirmacoes_formato where id = p_confirmacao;
  if not found then raise exception 'Confirmacao nao encontrada' using errcode = 'P0002'; end if;
  select prova_id into v_prova from public.banca_dna_inventarios where id = v_inventario;
  perform 1 from public.banca_provas_historicas where id = v_prova for update;
  perform 1 from public.banca_dna_inventarios where id = v_inventario for update;
  update public.banca_dna_confirmacoes_formato set estado = 'revoked'
    where id = p_confirmacao and estado = 'active';
  if not found then raise exception 'Confirmacao ja revogada' using errcode = '23514'; end if;
  update public.banca_dna_inventarios set estado = 'review_required'
    where prova_id = v_prova and estado = 'active' returning id into v_atual;
  insert into public.banca_dna_documental_auditoria
    (inventario_id, confirmacao_id, evento, administrador_id, justificativa)
    values (v_inventario, p_confirmacao, 'confirmacao_revogada', p_admin, trim(p_justificativa));
  if v_atual is not null then
    insert into public.banca_dna_documental_auditoria
      (inventario_id, evento, administrador_id, justificativa)
      values (v_atual, 'revisao_exigida', p_admin, trim(p_justificativa));
  end if;
end;
$$;

create function public.banca_dna_cobertura_inventario(p_inventario uuid)
returns table(numero integer, estado text) language sql stable security definer
set search_path = pg_catalog, pg_temp as $$
  select i.numero,
    case
      when v.estado <> 'active' then 'review_required'
      when d.id is null or d.prova_id <> v.prova_id or d.tipo <> 'prova'
        or d.sha256 <> v.documento_sha256 then 'documento_divergente'
      when count(c.id) = 0 then 'sem_cobertura'
      when bool_or(c.formato <> 'multipla_escolha_ae'
        or c.documento_sha256 <> v.documento_sha256 or c.versao_regra <> v.versao_regra)
        or max(c.pagina_inicial) > min(c.pagina_final) then 'conflitante'
      else 'coberta'
    end
  from public.banca_dna_inventario_itens i
  join public.banca_dna_inventarios v on v.id = i.inventario_id
  left join public.banca_dna_documentos d on d.id = v.documento_id
  left join public.banca_dna_confirmacao_itens ci on ci.inventario_id = i.inventario_id and ci.numero = i.numero
  left join public.banca_dna_confirmacoes_formato c on c.id = ci.confirmacao_id and c.estado = 'active'
  where i.inventario_id = p_inventario
  group by i.numero, v.estado, v.prova_id, v.documento_sha256, d.id, d.prova_id, d.tipo, d.sha256
  order by i.numero;
$$;

create function public.banca_dna_cobertura_completa(p_inventario uuid)
returns boolean language sql stable security definer set search_path = pg_catalog, pg_temp as $$
  select coalesce((
    select v.estado = 'active' and count(c.numero) = v.quantidade_declarada
      and coalesce(bool_and(c.estado = 'coberta'), false)
    from public.banca_dna_inventarios v
    left join public.banca_dna_cobertura_inventario(v.id) c on true
    where v.id = p_inventario
    group by v.estado, v.quantidade_declarada
  ), false);
$$;

create function public.banca_dna_cobertura_relatorio(p_inventario uuid)
returns jsonb language sql stable security definer set search_path = pg_catalog, pg_temp as $$
  select jsonb_build_object(
    'rows', coalesce(jsonb_agg(jsonb_build_object('numero', c.numero, 'estado', c.estado)
      order by c.numero), '[]'::jsonb),
    'complete', public.banca_dna_cobertura_completa(p_inventario))
  from public.banca_dna_cobertura_inventario(p_inventario) c;
$$;

revoke all on function public.banca_dna_registrar_inventario(uuid,uuid,text,text,text,integer,integer,integer[],integer,text,text,jsonb) from public, anon, authenticated;
revoke all on function public.banca_dna_confirmar_formato(uuid,uuid,text,text,integer[],integer,integer,integer,text,text,text) from public, anon, authenticated;
revoke all on function public.banca_dna_revogar_confirmacao(uuid,uuid,text) from public, anon, authenticated;
revoke all on function public.banca_dna_cobertura_inventario(uuid) from public, anon, authenticated;
revoke all on function public.banca_dna_cobertura_completa(uuid) from public, anon, authenticated;
revoke all on function public.banca_dna_cobertura_relatorio(uuid) from public, anon, authenticated;
grant execute on function public.banca_dna_registrar_inventario(uuid,uuid,text,text,text,integer,integer,integer[],integer,text,text,jsonb) to service_role;
grant execute on function public.banca_dna_confirmar_formato(uuid,uuid,text,text,integer[],integer,integer,integer,text,text,text) to service_role;
grant execute on function public.banca_dna_revogar_confirmacao(uuid,uuid,text) to service_role;
grant execute on function public.banca_dna_cobertura_inventario(uuid) to service_role;
grant execute on function public.banca_dna_cobertura_completa(uuid) to service_role;
grant execute on function public.banca_dna_cobertura_relatorio(uuid) to service_role;
notify pgrst, 'reload schema';
