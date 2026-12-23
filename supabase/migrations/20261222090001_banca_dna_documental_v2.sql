-- Evolui o contrato documental sem alterar inventarios, confirmacoes ou auditoria existentes.
-- Versoes legadas unicas por prova/tipo permanecem correntes; grupos ambiguos exigem selecao administrativa.

alter table public.banca_dna_documentos
  add column versao integer,
  add column corrente boolean not null default false;

with numeradas as (
  select id, row_number() over (partition by prova_id, tipo order by enviado_em, id)::integer as versao
  from public.banca_dna_documentos
)
update public.banca_dna_documentos d
set versao = n.versao
from numeradas n
where n.id = d.id;

with documentos_unicos as (
  select id, count(*) over (partition by prova_id, tipo) as quantidade
  from public.banca_dna_documentos
)
update public.banca_dna_documentos d
set corrente = true
from documentos_unicos u
where u.id = d.id and u.quantidade = 1;

alter table public.banca_dna_documentos
  alter column versao set not null,
  add constraint banca_dna_documentos_versao_positiva check (versao > 0);

create unique index banca_dna_documentos_versao_unica
  on public.banca_dna_documentos (prova_id, tipo, versao);
create unique index banca_dna_documentos_corrente_unico
  on public.banca_dna_documentos (prova_id, tipo) where corrente;

alter table public.banca_dna_inventarios
  add column documento_versao integer;

update public.banca_dna_inventarios i
set documento_versao = d.versao
from public.banca_dna_documentos d
where d.id = i.documento_id;

alter table public.banca_dna_inventarios
  alter column documento_versao set not null,
  add constraint banca_dna_inventarios_documento_versao_positiva check (documento_versao > 0);

alter table public.banca_dna_documental_auditoria
  alter column inventario_id drop not null,
  add column documento_id uuid references public.banca_dna_documentos(id) on delete restrict,
  add column detalhes jsonb not null default '{}'::jsonb;

alter table public.banca_dna_documental_auditoria
  drop constraint banca_dna_documental_auditoria_evento_check,
  add constraint banca_dna_documental_auditoria_evento_check
    check (evento in (
      'inventario_criado', 'inventario_substituido', 'confirmacao_criada',
      'confirmacao_revogada', 'revisao_exigida', 'documento_versao_criada', 'documento_versao_ativada',
      'conflito_registrado', 'conflito_resolvido'
    ));

alter table public.banca_dna_confirmacao_itens
  add constraint banca_dna_confirmacao_item_evidencia_unica
    unique (confirmacao_id, inventario_id, numero);

create table public.banca_dna_confirmacao_evidencias (
  id uuid primary key default gen_random_uuid(),
  confirmacao_id uuid not null,
  inventario_id uuid not null,
  numero integer not null,
  parte text not null check (parte in (
    'enunciado', 'alternativa_A', 'alternativa_B', 'alternativa_C',
    'alternativa_D', 'alternativa_E', 'contexto'
  )),
  fragmento integer not null check (fragmento > 0),
  pagina_pdf integer not null check (pagina_pdf between 1 and 1000),
  pagina_impressa text check (pagina_impressa is null or length(trim(pagina_impressa)) between 1 and 50),
  trecho text not null check (length(trim(trecho)) between 1 and 4000 and trecho ~ '[^[:space:]]'),
  criado_por uuid not null references auth.users(id) on delete restrict,
  criado_em timestamptz not null default clock_timestamp(),
  unique (confirmacao_id, numero, parte, fragmento),
  foreign key (confirmacao_id, inventario_id, numero)
    references public.banca_dna_confirmacao_itens(confirmacao_id, inventario_id, numero) on delete restrict
);

create table public.banca_dna_conflitos_documentais (
  id uuid primary key default gen_random_uuid(),
  inventario_id uuid not null references public.banca_dna_inventarios(id) on delete restrict,
  numero integer,
  confirmacao_id uuid,
  tipo text not null check (length(trim(tipo)) between 1 and 100),
  descricao text not null check (length(trim(descricao)) between 1 and 2000 and descricao ~ '[^[:space:]]'),
  estado text not null default 'open' check (estado in ('open', 'resolved')),
  criado_por uuid not null references auth.users(id) on delete restrict,
  criado_em timestamptz not null default clock_timestamp(),
  foreign key (inventario_id, numero)
    references public.banca_dna_inventario_itens(inventario_id, numero) on delete restrict,
  foreign key (confirmacao_id, inventario_id)
    references public.banca_dna_confirmacoes_formato(id, inventario_id) on delete restrict
);

create unique index banca_dna_conflito_aberto_por_questao
  on public.banca_dna_conflitos_documentais (inventario_id, numero, tipo)
  where estado = 'open' and numero is not null;

create table public.banca_dna_resolucoes_conflito (
  id uuid primary key default gen_random_uuid(),
  conflito_id uuid not null unique references public.banca_dna_conflitos_documentais(id) on delete restrict,
  decisao text not null check (length(trim(decisao)) between 1 and 100),
  justificativa text not null check (length(trim(justificativa)) between 1 and 2000 and justificativa ~ '[^[:space:]]'),
  evidencia text check (evidencia is null or (length(trim(evidencia)) between 1 and 4000 and evidencia ~ '[^[:space:]]')),
  resolvido_por uuid not null references auth.users(id) on delete restrict,
  resolvido_em timestamptz not null default clock_timestamp()
);

alter table public.banca_dna_confirmacao_evidencias enable row level security;
alter table public.banca_dna_conflitos_documentais enable row level security;
alter table public.banca_dna_resolucoes_conflito enable row level security;
revoke all on public.banca_dna_confirmacao_evidencias,
  public.banca_dna_conflitos_documentais, public.banca_dna_resolucoes_conflito
  from public, anon, authenticated, service_role;

create function public.banca_dna_exigir_admin()
returns uuid
language plpgsql
stable
security definer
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
revoke all on function public.banca_dna_exigir_admin() from public, anon, authenticated, service_role;

create function public.banca_dna_versionar_documento()
returns trigger
language plpgsql
set search_path = pg_catalog, pg_temp
as $$
declare
  v_versao integer;
begin
  perform 1 from public.banca_provas_historicas where id = new.prova_id for update;
  select coalesce(max(d.versao), 0) + 1 into v_versao
  from public.banca_dna_documentos d
  where d.prova_id = new.prova_id and d.tipo = new.tipo;
  if new.versao is not null and new.versao <> v_versao then
    raise exception 'Versao documental deve ser sequencial' using errcode = '22023';
  end if;
  new.versao := v_versao;
  new.corrente := not exists (
    select 1 from public.banca_dna_documentos d
    where d.prova_id = new.prova_id and d.tipo = new.tipo
  );
  return new;
end;
$$;

create function public.banca_dna_proteger_versao_documental()
returns trigger
language plpgsql
set search_path = pg_catalog, pg_temp
as $$
begin
  if (new.id, new.prova_id, new.tipo, new.nome_original, new.caminho_privado,
      new.sha256, new.tamanho_bytes, new.enviado_em, new.versao)
     is distinct from
     (old.id, old.prova_id, old.tipo, old.nome_original, old.caminho_privado,
      old.sha256, old.tamanho_bytes, old.enviado_em, old.versao)
      or (new.enviado_por is not null and new.enviado_por is distinct from old.enviado_por) then
    raise exception 'Metadados e hash de versao documental sao imutaveis' using errcode = '23514';
  end if;
  return new;
end;
$$;

create trigger banca_dna_documento_versionar
  before insert on public.banca_dna_documentos
  for each row execute function public.banca_dna_versionar_documento();
create trigger banca_dna_documento_versao_immutavel
  before update on public.banca_dna_documentos
  for each row execute function public.banca_dna_proteger_versao_documental();

create function public.banca_dna_auditar_versao_documento()
returns trigger
language plpgsql
security definer
set search_path = pg_catalog, pg_temp
as $$
begin
  if new.enviado_por is null or not exists (
    select 1 from public.administradores a where a.usuario_id = new.enviado_por
  ) then
    raise exception 'Versao documental requer administrador responsavel' using errcode = '42501';
  end if;
  insert into public.banca_dna_documental_auditoria
    (documento_id, evento, administrador_id, detalhes)
  values (new.id, 'documento_versao_criada', new.enviado_por,
    jsonb_build_object('prova_id', new.prova_id, 'tipo', new.tipo, 'versao', new.versao,
      'sha256', new.sha256, 'tamanho_bytes', new.tamanho_bytes));
  return new;
end;
$$;
create trigger banca_dna_documento_auditar_insercao
  after insert on public.banca_dna_documentos
  for each row execute function public.banca_dna_auditar_versao_documento();

revoke insert on public.banca_dna_documentos from service_role;

create function public.banca_dna_registrar_versao_documento(
  p_documento uuid, p_prova uuid, p_tipo text, p_nome_original text,
  p_caminho_privado text, p_sha256 text, p_tamanho_bytes integer
) returns integer
language plpgsql
security definer
set search_path = pg_catalog, pg_temp
as $$
declare
  v_admin uuid := public.banca_dna_exigir_admin();
  v_versao integer;
begin
  if p_documento is null or p_prova is null
      or p_tipo not in ('prova', 'gabarito')
      or length(coalesce(trim(p_nome_original), '')) not between 1 and 255
      or p_caminho_privado is distinct from
        p_prova::text || '/versions/' || p_documento::text || '/' || p_tipo || '.pdf'
      or p_sha256 is null or p_sha256 !~ '^[0-9a-f]{64}$'
      or p_tamanho_bytes is null or p_tamanho_bytes not between 8 and 20971520
      or not exists (select 1 from storage.objects o
        where o.bucket_id = 'banca-dna-historicos' and o.name = p_caminho_privado) then
    raise exception 'Metadados ou objeto da versao documental invalidos' using errcode = '22023';
  end if;
  perform 1 from public.banca_provas_historicas where id = p_prova for update;
  if not found then raise exception 'Prova historica nao encontrada' using errcode = 'P0002'; end if;
  if exists (select 1 from public.banca_dna_documentos d
      where d.prova_id = p_prova and d.tipo = p_tipo and d.sha256 = p_sha256) then
    raise exception 'Esta versao documental ja foi cadastrada' using errcode = '23505';
  end if;
  insert into public.banca_dna_documentos
    (id, prova_id, tipo, nome_original, caminho_privado, sha256, tamanho_bytes, enviado_por)
  values (p_documento, p_prova, p_tipo, trim(p_nome_original), p_caminho_privado,
    p_sha256, p_tamanho_bytes, v_admin)
  returning versao into v_versao;
  return v_versao;
end;
$$;

create function public.banca_dna_solicitar_extracao(p_prova uuid)
returns uuid
language plpgsql
security definer
set search_path = pg_catalog, pg_temp
as $$
declare
  v_admin uuid := public.banca_dna_exigir_admin();
begin
  perform 1 from public.banca_provas_historicas where id = p_prova for update;
  if not found then raise exception 'Prova nao encontrada' using errcode = 'P0002'; end if;
  if (select count(*) from public.banca_dna_documentos
      where prova_id = p_prova and tipo = 'prova' and corrente) <> 1
      or (select count(*) from public.banca_dna_documentos
        where prova_id = p_prova and tipo = 'gabarito' and corrente) <> 1 then
    raise exception 'Versoes correntes de prova e gabarito obrigatorias' using errcode = '22023';
  end if;
  return public.banca_dna_enfileirar(v_admin, p_prova, 'extrair_prova');
end;
$$;

create function public.banca_dna_exigir_documento_corrente_lote()
returns trigger
language plpgsql
security definer
set search_path = pg_catalog, pg_temp
as $$
declare
  v_prova uuid;
begin
  select prova_id into v_prova from public.banca_dna_documentos where id = new.documento_id;
  if not found then raise exception 'Documento da extracao nao encontrado' using errcode = 'P0002'; end if;
  perform 1 from public.banca_provas_historicas where id = v_prova for update;
  if not exists (select 1 from public.banca_dna_documentos d
      where d.id = new.documento_id and d.prova_id = v_prova and d.tipo = 'prova' and d.corrente) then
    raise exception 'Versao documental mudou durante a extracao' using errcode = '40001';
  end if;
  return new;
end;
$$;
create trigger banca_dna_lote_exige_versao_corrente
  before insert on public.banca_dna_lotes_extracao
  for each row execute function public.banca_dna_exigir_documento_corrente_lote();

create function public.banca_dna_exigir_documento_corrente_conclusao()
returns trigger
language plpgsql
security definer
set search_path = pg_catalog, pg_temp
as $$
declare
  v_prova uuid;
begin
  select d.prova_id into v_prova
  from public.banca_dna_documentos d
  join public.banca_dna_tarefas t on t.prova_id = d.prova_id
  where d.id = new.documento_id and t.id = new.tarefa_id and t.execucao_id = new.execucao_id;
  if not found then raise exception 'Documento e execucao nao correspondem' using errcode = '22023'; end if;
  perform 1 from public.banca_provas_historicas where id = v_prova for update;
  if not exists (select 1 from public.banca_dna_documentos d
      where d.id = new.documento_id and d.prova_id = v_prova and d.tipo = 'prova' and d.corrente)
      or not exists (select 1 from public.banca_dna_lotes_extracao l
        where l.tarefa_id = new.tarefa_id and l.execucao_id = new.execucao_id
          and l.documento_id = new.documento_id)
      or exists (select 1 from public.banca_dna_lotes_extracao l
        where l.tarefa_id = new.tarefa_id and l.execucao_id = new.execucao_id
          and l.documento_id <> new.documento_id) then
    raise exception 'Versao documental mudou antes da conclusao' using errcode = '40001';
  end if;
  return new;
end;
$$;
create trigger banca_dna_conclusao_exige_versao_corrente
  before insert on public.banca_dna_extracoes_concluidas
  for each row execute function public.banca_dna_exigir_documento_corrente_conclusao();

create function public.banca_dna_ativar_versao_documento(p_documento uuid)
returns integer
language plpgsql
security definer
set search_path = pg_catalog, pg_temp
as $$
declare
  v_admin uuid := public.banca_dna_exigir_admin();
  v_prova uuid;
  v_tipo text;
  v_versao integer;
  v_ja_corrente boolean;
  v_anterior uuid;
  v_inventario uuid;
begin
  select prova_id into v_prova from public.banca_dna_documentos where id = p_documento;
  if not found then raise exception 'Documento nao encontrado' using errcode = 'P0002'; end if;
  perform 1 from public.banca_provas_historicas where id = v_prova for update;
  select tipo, versao, corrente into v_tipo, v_versao, v_ja_corrente
  from public.banca_dna_documentos where id = p_documento for update;
  if not found then raise exception 'Documento nao encontrado' using errcode = 'P0002'; end if;
  if v_ja_corrente then
    raise exception 'Versao documental ja esta corrente' using errcode = '23514';
  end if;
  select id into v_anterior from public.banca_dna_documentos
  where prova_id = v_prova and tipo = v_tipo and corrente for update;
  update public.banca_dna_documentos set corrente = false
  where prova_id = v_prova and tipo = v_tipo and corrente;
  update public.banca_dna_documentos set corrente = true where id = p_documento;
  if v_tipo = 'prova' then
    update public.banca_dna_inventarios set estado = 'review_required'
    where prova_id = v_prova and estado = 'active' and documento_id is distinct from p_documento
    returning id into v_inventario;
  end if;
  insert into public.banca_dna_documental_auditoria
    (inventario_id, documento_id, evento, administrador_id, detalhes)
  values (
    v_inventario, p_documento, 'documento_versao_ativada', v_admin,
    jsonb_build_object('prova_id', v_prova, 'tipo', v_tipo, 'versao', v_versao, 'versao_anterior_id', v_anterior)
  );
  return v_versao;
end;
$$;

create function public.banca_dna_registrar_inventario(
  p_documento uuid, p_sha256 text, p_identificacao text, p_fonte_url text,
  p_total_paginas integer, p_quantidade integer, p_numeros integer[],
  p_evidencia_pagina integer, p_evidencia text, p_regra text, p_exclusoes jsonb
) returns uuid
language plpgsql
security definer
set search_path = pg_catalog, pg_temp
as $$
declare
  v_admin uuid := public.banca_dna_exigir_admin();
  v_documento public.banca_dna_documentos%rowtype;
  v_anterior uuid;
  v_id uuid;
  v_exclusao jsonb;
begin
  select prova_id into v_documento.prova_id
  from public.banca_dna_documentos where id = p_documento;
  if not found then raise exception 'Documento nao encontrado' using errcode = 'P0002'; end if;
  perform 1 from public.banca_provas_historicas where id = v_documento.prova_id for update;
  select * into v_documento from public.banca_dna_documentos where id = p_documento for update;
  if v_documento.tipo <> 'prova' or not v_documento.corrente or v_documento.sha256 is distinct from p_sha256 then
    raise exception 'Documento nao corrente ou hash divergente' using errcode = '22023';
  end if;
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
      or jsonb_typeof(p_exclusoes) is distinct from 'array'
      or coalesce(jsonb_array_length(case when jsonb_typeof(p_exclusoes) = 'array'
        then p_exclusoes else '[]'::jsonb end), 0) > 100 then
    raise exception 'Inventario invalido' using errcode = '22023';
  end if;
  for v_exclusao in select value from jsonb_array_elements(p_exclusoes) loop
    if jsonb_typeof(v_exclusao) <> 'object'
        or length(coalesce(trim(v_exclusao->>'tipo'), '')) not between 1 and 100
        or length(coalesce(trim(v_exclusao->>'descricao'), '')) not between 1 and 1000
        or coalesce(v_exclusao->>'pagina_inicial', '') !~ '^[1-9][0-9]{0,3}$'
        or coalesce(v_exclusao->>'pagina_final', '') !~ '^[1-9][0-9]{0,3}$'
        or (case
          when coalesce(v_exclusao->>'pagina_inicial', '') ~ '^[1-9][0-9]{0,3}$'
            and coalesce(v_exclusao->>'pagina_final', '') ~ '^[1-9][0-9]{0,3}$'
          then (v_exclusao->>'pagina_inicial')::integer > (v_exclusao->>'pagina_final')::integer
            or (v_exclusao->>'pagina_final')::integer > p_total_paginas
          else false end) then
      raise exception 'Exclusao invalida' using errcode = '22023';
    end if;
  end loop;
  select id into v_anterior from public.banca_dna_inventarios
  where prova_id = v_documento.prova_id and estado in ('active', 'review_required') for update;
  if found then
    update public.banca_dna_inventarios set estado = 'superseded' where id = v_anterior;
    insert into public.banca_dna_documental_auditoria (inventario_id, evento, administrador_id)
    values (v_anterior, 'inventario_substituido', v_admin);
  end if;
  insert into public.banca_dna_inventarios
    (prova_id, documento_id, documento_sha256, documento_versao, identificacao, fonte_url,
     total_paginas, quantidade_declarada, evidencia_pagina, evidencia, versao_regra, confirmado_por)
  values (v_documento.prova_id, p_documento, p_sha256, v_documento.versao, trim(p_identificacao),
    trim(p_fonte_url), p_total_paginas, p_quantidade, p_evidencia_pagina, trim(p_evidencia),
    trim(p_regra), v_admin)
  returning id into v_id;
  insert into public.banca_dna_inventario_itens (inventario_id, numero)
    select v_id, n from unnest(p_numeros) n;
  insert into public.banca_dna_inventario_exclusoes
    (inventario_id, tipo, descricao, pagina_inicial, pagina_final)
    select v_id, trim(e->>'tipo'), trim(e->>'descricao'),
      (e->>'pagina_inicial')::integer, (e->>'pagina_final')::integer
    from jsonb_array_elements(p_exclusoes) e;
  insert into public.banca_dna_documental_auditoria (inventario_id, evento, administrador_id, documento_id)
  values (v_id, 'inventario_criado', v_admin, p_documento);
  return v_id;
end;
$$;

create function public.banca_dna_confirmar_formato(
  p_inventario uuid, p_sha256 text, p_modalidade text, p_numeros integer[],
  p_pagina_inicial integer, p_pagina_final integer, p_evidencia_pagina integer,
  p_evidencia text, p_formato text, p_regra text, p_evidencias jsonb
) returns uuid
language plpgsql
security definer
set search_path = pg_catalog, pg_temp
as $$
declare
  v_admin uuid := public.banca_dna_exigir_admin();
  v_inventario public.banca_dna_inventarios%rowtype;
  v_id uuid;
  v_numero integer;
  v_conflito uuid;
begin
  select prova_id into v_inventario.prova_id
  from public.banca_dna_inventarios where id = p_inventario;
  if not found then raise exception 'Inventario nao encontrado' using errcode = 'P0002'; end if;
  perform 1 from public.banca_provas_historicas where id = v_inventario.prova_id for update;
  select * into v_inventario from public.banca_dna_inventarios where id = p_inventario for update;
  if v_inventario.estado <> 'active'
      or v_inventario.documento_sha256 is distinct from p_sha256
      or not exists (select 1 from public.banca_dna_documentos d
        where d.id = v_inventario.documento_id and d.prova_id = v_inventario.prova_id
          and d.tipo = 'prova' and d.sha256 = p_sha256
          and d.versao = v_inventario.documento_versao and d.corrente) then
    raise exception 'Inventario ou versao documental invalida' using errcode = '22023';
  end if;
  if p_modalidade is null or p_modalidade not in ('documento', 'paginas', 'questao')
      or p_formato is null or p_formato not in ('multipla_escolha_ae', 'outro', 'desconhecido')
      or p_numeros is null or cardinality(p_numeros) < 1 or cardinality(p_numeros) > 10000
      or (select count(distinct n) from unnest(p_numeros) n) <> cardinality(p_numeros)
      or exists (select 1 from unnest(p_numeros) n where n is null or not exists
        (select 1 from public.banca_dna_inventario_itens i where i.inventario_id = p_inventario and i.numero = n))
      or (p_modalidade = 'questao' and cardinality(p_numeros) <> 1)
      or (p_modalidade = 'documento' and cardinality(p_numeros) <> v_inventario.quantidade_declarada)
      or p_pagina_inicial is null or p_pagina_final is null
      or p_pagina_inicial < 1 or p_pagina_final < p_pagina_inicial
      or p_pagina_final > v_inventario.total_paginas
      or p_evidencia_pagina is null or p_evidencia_pagina not between p_pagina_inicial and p_pagina_final
      or length(coalesce(trim(p_evidencia), '')) not between 1 and 4000 or p_evidencia !~ '[^[:space:]]'
      or length(coalesce(trim(p_regra), '')) not between 1 and 100
      or p_regra is distinct from v_inventario.versao_regra
      or jsonb_typeof(p_evidencias) is distinct from 'array'
      or coalesce(jsonb_array_length(case when jsonb_typeof(p_evidencias) = 'array'
        then p_evidencias else '[]'::jsonb end), 0) < cardinality(p_numeros)
      or coalesce(jsonb_array_length(case when jsonb_typeof(p_evidencias) = 'array'
        then p_evidencias else '[]'::jsonb end), 0) > 60000 then
    raise exception 'Confirmacao invalida' using errcode = '22023';
  end if;
  if exists (
    select 1 from jsonb_array_elements(p_evidencias) e
    where jsonb_typeof(e) <> 'object'
      or coalesce(e->>'numero', '') !~ '^[1-9][0-9]{0,8}$'
      or case when coalesce(e->>'numero', '') ~ '^[1-9][0-9]{0,8}$'
        then (e->>'numero')::integer <> all(p_numeros) else false end
      or coalesce(e->>'parte', '') not in (
        'enunciado', 'alternativa_A', 'alternativa_B', 'alternativa_C',
        'alternativa_D', 'alternativa_E', 'contexto'
      )
      or coalesce(e->>'fragmento', '') !~ '^[1-9][0-9]{0,4}$'
      or coalesce(e->>'pagina_pdf', '') !~ '^[1-9][0-9]{0,3}$'
      or case when coalesce(e->>'pagina_pdf', '') ~ '^[1-9][0-9]{0,3}$'
        then (e->>'pagina_pdf')::integer not between p_pagina_inicial and p_pagina_final
        else false end
      or length(coalesce(trim(e->>'trecho'), '')) not between 1 and 4000
      or coalesce(e->>'trecho', '') !~ '[^[:space:]]'
      or (e ? 'pagina_impressa' and
        (jsonb_typeof(e->'pagina_impressa') <> 'string'
          or length(trim(e->>'pagina_impressa')) not between 1 and 50))
  ) then
    raise exception 'Fragmento documental invalido' using errcode = '22023';
  end if;
  if exists (
    select 1 from jsonb_array_elements(p_evidencias) e
    where coalesce(e->>'numero', '') ~ '^[1-9][0-9]{0,8}$'
      and coalesce(e->>'fragmento', '') ~ '^[1-9][0-9]{0,4}$'
    group by (e->>'numero')::integer, e->>'parte'
    having count(*) <> count(distinct (e->>'fragmento')::integer)
      or min((e->>'fragmento')::integer) <> 1
      or max((e->>'fragmento')::integer) <> count(*)
  ) then
    raise exception 'Sequencia de fragmentos invalida' using errcode = '22023';
  end if;
  if exists (
    select n.numero, parte.nome
    from unnest(p_numeros) n(numero)
    cross join unnest(case when p_formato = 'multipla_escolha_ae'
      then array['enunciado','alternativa_A','alternativa_B','alternativa_C','alternativa_D','alternativa_E']::text[]
      else array['enunciado','contexto']::text[] end) parte(nome)
    where not exists (
      select 1 from jsonb_array_elements(p_evidencias) e
      where case when coalesce(e->>'numero', '') ~ '^[1-9][0-9]{0,8}$'
        then (e->>'numero')::integer = n.numero and e->>'parte' = parte.nome
        else false end
    )
  ) then
    raise exception 'Falta evidência de enunciado ou alternativa para questão confirmada' using errcode = '22023';
  end if;
  insert into public.banca_dna_confirmacoes_formato
    (inventario_id, documento_sha256, modalidade, pagina_inicial, pagina_final,
     evidencia_pagina, evidencia, formato, versao_regra, confirmado_por)
  values (p_inventario, p_sha256, p_modalidade, p_pagina_inicial, p_pagina_final,
    p_evidencia_pagina, trim(p_evidencia), p_formato, p_regra, v_admin)
  returning id into v_id;
  insert into public.banca_dna_confirmacao_itens (confirmacao_id, inventario_id, numero)
    select v_id, p_inventario, n from unnest(p_numeros) n;
  insert into public.banca_dna_confirmacao_evidencias
    (confirmacao_id, inventario_id, numero, parte, fragmento, pagina_pdf, pagina_impressa, trecho, criado_por)
  select v_id, p_inventario, (e->>'numero')::integer, e->>'parte',
    (e->>'fragmento')::integer, (e->>'pagina_pdf')::integer,
    nullif(trim(e->>'pagina_impressa'), ''), e->>'trecho', v_admin
  from jsonb_array_elements(p_evidencias) e;
  insert into public.banca_dna_documental_auditoria
    (inventario_id, confirmacao_id, evento, administrador_id, documento_id, detalhes)
  values (p_inventario, v_id, 'confirmacao_criada', v_admin, v_inventario.documento_id,
    jsonb_build_object('documento_versao', v_inventario.documento_versao, 'evidencias', jsonb_array_length(p_evidencias)));
  for v_numero in select unnest(p_numeros) loop
    if exists (
      select 1 from public.banca_dna_confirmacao_itens ci
      join public.banca_dna_confirmacoes_formato c on c.id = ci.confirmacao_id
      where ci.inventario_id = p_inventario and ci.numero = v_numero
        and c.estado = 'active' and c.id <> v_id
        and (c.formato <> p_formato
          or c.pagina_inicial > p_pagina_final or p_pagina_inicial > c.pagina_final)
    ) then
      insert into public.banca_dna_conflitos_documentais
        (inventario_id, numero, confirmacao_id, tipo, descricao, criado_por)
      values (p_inventario, v_numero, v_id, 'confirmacao_divergente',
        'Confirmacoes humanas registraram formato ou paginas incompativeis.', v_admin)
      on conflict (inventario_id, numero, tipo) where estado = 'open' and numero is not null
      do nothing returning id into v_conflito;
      if v_conflito is not null then
        insert into public.banca_dna_documental_auditoria
          (inventario_id, confirmacao_id, evento, administrador_id, documento_id, detalhes)
        values (p_inventario, v_id, 'conflito_registrado', v_admin, v_inventario.documento_id,
          jsonb_build_object('conflito_id', v_conflito, 'numero', v_numero, 'tipo', 'confirmacao_divergente'));
      end if;
      v_conflito := null;
    end if;
  end loop;
  return v_id;
end;
$$;

create function public.banca_dna_revogar_confirmacao(p_confirmacao uuid, p_justificativa text)
returns void
language plpgsql
security definer
set search_path = pg_catalog, pg_temp
as $$
declare
  v_admin uuid := public.banca_dna_exigir_admin();
  v_inventario uuid;
  v_prova uuid;
begin
  if length(coalesce(trim(p_justificativa), '')) not between 1 and 2000 then
    raise exception 'Justificativa obrigatoria' using errcode = '22023';
  end if;
  select inventario_id into v_inventario
  from public.banca_dna_confirmacoes_formato where id = p_confirmacao;
  if not found then raise exception 'Confirmacao nao encontrada' using errcode = 'P0002'; end if;
  select prova_id into v_prova from public.banca_dna_inventarios where id = v_inventario;
  perform 1 from public.banca_provas_historicas where id = v_prova for update;
  perform 1 from public.banca_dna_inventarios where id = v_inventario for update;
  update public.banca_dna_confirmacoes_formato set estado = 'revoked'
  where id = p_confirmacao and estado = 'active';
  if not found then raise exception 'Confirmacao ja revogada' using errcode = '23514'; end if;
  update public.banca_dna_inventarios set estado = 'review_required'
  where id = v_inventario and estado = 'active';
  insert into public.banca_dna_documental_auditoria
    (inventario_id, confirmacao_id, evento, administrador_id, justificativa, documento_id)
  select v_inventario, p_confirmacao, 'confirmacao_revogada', v_admin, trim(p_justificativa), documento_id
  from public.banca_dna_inventarios where id = v_inventario;
  insert into public.banca_dna_documental_auditoria
    (inventario_id, evento, administrador_id, justificativa, documento_id)
  select v_inventario, 'revisao_exigida', v_admin, trim(p_justificativa), documento_id
  from public.banca_dna_inventarios where id = v_inventario;
end;
$$;

create function public.banca_dna_registrar_conflito(
  p_inventario uuid, p_numero integer, p_confirmacao uuid, p_tipo text, p_descricao text
) returns uuid
language plpgsql
security definer
set search_path = pg_catalog, pg_temp
as $$
declare
  v_admin uuid := public.banca_dna_exigir_admin();
  v_prova uuid;
  v_id uuid;
begin
  select prova_id into v_prova from public.banca_dna_inventarios where id = p_inventario;
  if not found then raise exception 'Inventario nao encontrado' using errcode = 'P0002'; end if;
  perform 1 from public.banca_provas_historicas where id = v_prova for update;
  perform 1 from public.banca_dna_inventarios where id = p_inventario for update;
  if (p_numero is not null and not exists (
        select 1 from public.banca_dna_inventario_itens
        where inventario_id = p_inventario and numero = p_numero))
      or (p_confirmacao is not null and not exists (
        select 1 from public.banca_dna_confirmacoes_formato
        where id = p_confirmacao and inventario_id = p_inventario))
      or length(coalesce(trim(p_tipo), '')) not between 1 and 100
      or length(coalesce(trim(p_descricao), '')) not between 1 and 2000
      or p_descricao !~ '[^[:space:]]' then
    raise exception 'Conflito documental invalido' using errcode = '22023';
  end if;
  insert into public.banca_dna_conflitos_documentais
    (inventario_id, numero, confirmacao_id, tipo, descricao, criado_por)
  values (p_inventario, p_numero, p_confirmacao, trim(p_tipo), trim(p_descricao), v_admin)
  returning id into v_id;
  insert into public.banca_dna_documental_auditoria
    (inventario_id, confirmacao_id, evento, administrador_id, detalhes)
  values (p_inventario, p_confirmacao, 'conflito_registrado', v_admin,
    jsonb_build_object('conflito_id', v_id, 'numero', p_numero, 'tipo', trim(p_tipo)));
  return v_id;
end;
$$;

create function public.banca_dna_resolver_conflito(
  p_conflito uuid, p_decisao text, p_justificativa text, p_evidencia text
) returns uuid
language plpgsql
security definer
set search_path = pg_catalog, pg_temp
as $$
declare
  v_admin uuid := public.banca_dna_exigir_admin();
  v_inventario uuid;
  v_prova uuid;
  v_resolucao uuid;
begin
  select inventario_id into v_inventario
  from public.banca_dna_conflitos_documentais where id = p_conflito;
  if not found then raise exception 'Conflito nao encontrado' using errcode = 'P0002'; end if;
  select prova_id into v_prova from public.banca_dna_inventarios where id = v_inventario;
  perform 1 from public.banca_provas_historicas where id = v_prova for update;
  perform 1 from public.banca_dna_inventarios where id = v_inventario for update;
  perform 1 from public.banca_dna_conflitos_documentais where id = p_conflito and estado = 'open' for update;
  if not found then raise exception 'Conflito ja resolvido' using errcode = '23514'; end if;
  if length(coalesce(trim(p_decisao), '')) not between 1 and 100
      or length(coalesce(trim(p_justificativa), '')) not between 1 and 2000
      or p_justificativa !~ '[^[:space:]]'
      or (p_evidencia is not null and
        (length(trim(p_evidencia)) not between 1 and 4000 or p_evidencia !~ '[^[:space:]]')) then
    raise exception 'Resolucao documental invalida' using errcode = '22023';
  end if;
  insert into public.banca_dna_resolucoes_conflito
    (conflito_id, decisao, justificativa, evidencia, resolvido_por)
  values (p_conflito, trim(p_decisao), trim(p_justificativa), nullif(trim(p_evidencia), ''), v_admin)
  returning id into v_resolucao;
  update public.banca_dna_conflitos_documentais set estado = 'resolved' where id = p_conflito;
  insert into public.banca_dna_documental_auditoria
    (inventario_id, evento, administrador_id, justificativa, detalhes)
  values (v_inventario, 'conflito_resolvido', v_admin, trim(p_justificativa),
    jsonb_build_object('conflito_id', p_conflito, 'resolucao_id', v_resolucao, 'decisao', trim(p_decisao)));
  return v_resolucao;
end;
$$;

create or replace function public.banca_dna_cobertura_inventario(p_inventario uuid)
returns table(numero integer, estado text)
language plpgsql
stable
security definer
set search_path = pg_catalog, pg_temp
as $$
begin
  perform public.banca_dna_exigir_admin();
  return query
  select i.numero,
    case
      when v.estado <> 'active' then 'review_required'
      when d.id is null or d.prova_id <> v.prova_id or d.tipo <> 'prova'
        or d.sha256 <> v.documento_sha256 or d.versao <> v.documento_versao or not d.corrente
        then 'documento_divergente'
      when exists (select 1 from public.banca_dna_conflitos_documentais x
        where x.inventario_id = v.id and x.estado = 'open' and (x.numero is null or x.numero = i.numero))
        then 'conflitante'
      when count(c.id) filter (where c.id is not null and
        (select count(distinct e.parte) from public.banca_dna_confirmacao_evidencias e
          where e.confirmacao_id = c.id and e.numero = i.numero) >= 6) = 0
        then case when count(c.id) = 0 then 'sem_cobertura' else 'review_required' end
      when bool_or(c.formato <> 'multipla_escolha_ae'
        or c.documento_sha256 <> v.documento_sha256 or c.versao_regra <> v.versao_regra)
        or max(c.pagina_inicial) > min(c.pagina_final)
        then 'conflitante'
      else 'coberta'
    end
  from public.banca_dna_inventario_itens i
  join public.banca_dna_inventarios v on v.id = i.inventario_id
  left join public.banca_dna_documentos d on d.id = v.documento_id
  left join public.banca_dna_confirmacao_itens ci on ci.inventario_id = i.inventario_id and ci.numero = i.numero
  left join public.banca_dna_confirmacoes_formato c on c.id = ci.confirmacao_id and c.estado = 'active'
  where i.inventario_id = p_inventario
  group by i.numero, v.id, v.estado, v.prova_id, v.documento_sha256, v.documento_versao,
    v.versao_regra, d.id, d.prova_id, d.tipo, d.sha256, d.versao, d.corrente
  order by i.numero;
end;
$$;

create or replace function public.banca_dna_cobertura_completa(p_inventario uuid)
returns boolean
language plpgsql
stable
security definer
set search_path = pg_catalog, pg_temp
as $$
begin
  perform public.banca_dna_exigir_admin();
  return coalesce((
    select v.estado = 'active' and count(c.numero) = v.quantidade_declarada
      and coalesce(bool_and(c.estado = 'coberta'), false)
    from public.banca_dna_inventarios v
    left join public.banca_dna_cobertura_inventario(v.id) c on true
    where v.id = p_inventario
    group by v.estado, v.quantidade_declarada
  ), false);
end;
$$;

create or replace function public.banca_dna_cobertura_relatorio(p_inventario uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = pg_catalog, pg_temp
as $$
begin
  perform public.banca_dna_exigir_admin();
  return (
    select jsonb_build_object(
      'rows', coalesce(jsonb_agg(jsonb_build_object('numero', c.numero, 'estado', c.estado)
        order by c.numero), '[]'::jsonb),
      'complete', public.banca_dna_cobertura_completa(p_inventario))
    from public.banca_dna_cobertura_inventario(p_inventario) c
  );
end;
$$;

create function public.banca_dna_listar_inventarios(p_prova uuid default null)
returns table(
  id uuid, prova_id uuid, documento_id uuid, documento_sha256 text, documento_versao integer,
  estado text, total_paginas integer, quantidade_declarada integer, versao_regra text,
  confirmado_por uuid, confirmado_em timestamptz
)
language plpgsql
stable
security definer
set search_path = pg_catalog, pg_temp
as $$
begin
  perform public.banca_dna_exigir_admin();
  return query
  select i.id, i.prova_id, i.documento_id, i.documento_sha256, i.documento_versao,
    i.estado, i.total_paginas, i.quantidade_declarada, i.versao_regra,
    i.confirmado_por, i.confirmado_em
  from public.banca_dna_inventarios i
  where p_prova is null or i.prova_id = p_prova
  order by i.confirmado_em desc, i.id;
end;
$$;

create function public.banca_dna_listar_auditoria(p_inventario uuid)
returns table(
  id bigint, evento text, confirmacao_id uuid, documento_id uuid, administrador_id uuid,
  justificativa text, detalhes jsonb, criado_em timestamptz
)
language plpgsql
stable
security definer
set search_path = pg_catalog, pg_temp
as $$
begin
  perform public.banca_dna_exigir_admin();
  return query
  select a.id, a.evento, a.confirmacao_id, a.documento_id, a.administrador_id,
    a.justificativa, a.detalhes, a.criado_em
  from public.banca_dna_documental_auditoria a
  where a.inventario_id = p_inventario
  order by a.criado_em, a.id;
end;
$$;

-- A solicitacao passa a usar a sessao autenticada; a assinatura antiga nao permanece como bypass.
revoke all on function public.banca_dna_solicitar_extracao(uuid,uuid)
  from public, anon, authenticated, service_role;
revoke all on function public.banca_dna_solicitar_extracao(uuid)
  from public, anon, authenticated, service_role;
grant execute on function public.banca_dna_solicitar_extracao(uuid) to authenticated;

revoke all on function public.banca_dna_registrar_inventario(uuid,uuid,text,text,text,integer,integer,integer[],integer,text,text,jsonb)
  from public, anon, authenticated, service_role;
revoke all on function public.banca_dna_confirmar_formato(uuid,uuid,text,text,integer[],integer,integer,integer,text,text,text)
  from public, anon, authenticated, service_role;
revoke all on function public.banca_dna_revogar_confirmacao(uuid,uuid,text)
  from public, anon, authenticated, service_role;
revoke all on function public.banca_dna_cobertura_inventario(uuid),
  public.banca_dna_cobertura_completa(uuid),
  public.banca_dna_cobertura_relatorio(uuid)
  from public, anon, service_role;

revoke all on function public.banca_dna_ativar_versao_documento(uuid),
  public.banca_dna_registrar_versao_documento(uuid,uuid,text,text,text,text,integer),
  public.banca_dna_registrar_inventario(uuid,text,text,text,integer,integer,integer[],integer,text,text,jsonb),
  public.banca_dna_confirmar_formato(uuid,text,text,integer[],integer,integer,integer,text,text,text,jsonb),
  public.banca_dna_revogar_confirmacao(uuid,text),
  public.banca_dna_registrar_conflito(uuid,integer,uuid,text,text),
  public.banca_dna_resolver_conflito(uuid,text,text,text),
  public.banca_dna_cobertura_inventario(uuid),
  public.banca_dna_cobertura_completa(uuid),
  public.banca_dna_cobertura_relatorio(uuid),
  public.banca_dna_listar_inventarios(uuid),
  public.banca_dna_listar_auditoria(uuid),
  public.banca_dna_versionar_documento(),
  public.banca_dna_proteger_versao_documental(),
  public.banca_dna_auditar_versao_documento(),
  public.banca_dna_exigir_documento_corrente_lote(),
  public.banca_dna_exigir_documento_corrente_conclusao()
  from public, anon, authenticated, service_role;

grant execute on function public.banca_dna_ativar_versao_documento(uuid),
  public.banca_dna_registrar_versao_documento(uuid,uuid,text,text,text,text,integer),
  public.banca_dna_registrar_inventario(uuid,text,text,text,integer,integer,integer[],integer,text,text,jsonb),
  public.banca_dna_confirmar_formato(uuid,text,text,integer[],integer,integer,integer,text,text,text,jsonb),
  public.banca_dna_revogar_confirmacao(uuid,text),
  public.banca_dna_registrar_conflito(uuid,integer,uuid,text,text),
  public.banca_dna_resolver_conflito(uuid,text,text,text),
  public.banca_dna_cobertura_inventario(uuid),
  public.banca_dna_cobertura_completa(uuid),
  public.banca_dna_cobertura_relatorio(uuid),
  public.banca_dna_listar_inventarios(uuid),
  public.banca_dna_listar_auditoria(uuid)
  to authenticated;

notify pgrst, 'reload schema';
