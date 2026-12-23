-- Frente 4.3: manifesto imutavel de decisoes documentais com hash SHA-256.
-- Gerado somente com cobertura completa; verificado por integridade (hash
-- recalculado) e atualidade (payload reconstruido igual ao armazenado).

alter table public.banca_dna_documental_auditoria
  drop constraint banca_dna_documental_auditoria_evento_check,
  add constraint banca_dna_documental_auditoria_evento_check
    check (evento in (
      'inventario_criado', 'inventario_substituido', 'confirmacao_criada',
      'confirmacao_revogada', 'revisao_exigida', 'documento_versao_criada',
      'documento_versao_ativada', 'documento_versao_revogada',
      'conflito_registrado', 'conflito_resolvido',
      'inventario_vinculado_tarefa', 'confirmacao_atestada_multipagina',
      'manifesto_decisoes_gerado'
    ));

create table public.banca_dna_manifestos_decisoes (
  id uuid primary key default gen_random_uuid(),
  inventario_id uuid not null references public.banca_dna_inventarios(id) on delete restrict,
  payload jsonb not null check (jsonb_typeof(payload) = 'object'),
  payload_sha256 text not null check (payload_sha256 ~ '^[0-9a-f]{64}$'),
  gerado_por uuid not null references auth.users(id) on delete restrict,
  gerado_em timestamptz not null default clock_timestamp(),
  unique (inventario_id, payload_sha256),
  constraint banca_dna_manifesto_hash_confere check (
    payload_sha256 = encode(extensions.digest(convert_to(payload::text, 'UTF8'), 'sha256'), 'hex')
  )
);

alter table public.banca_dna_manifestos_decisoes enable row level security;
revoke all on public.banca_dna_manifestos_decisoes
  from public, anon, authenticated, service_role;

create trigger banca_dna_manifesto_decisoes_immutavel
  before update or delete on public.banca_dna_manifestos_decisoes
  for each row execute function public.banca_dna_integridade_proteger_registro();

-- Construtor interno: sem campos volateis (datas de geracao, ids de execucao),
-- para que a reconstrucao do mesmo estado produza o mesmo payload.
create function public.banca_dna_manifesto_payload_interno(p_inventario uuid)
returns jsonb
language sql
stable
security definer
set search_path = pg_catalog, pg_temp
as $$
  select jsonb_build_object(
    'versao_manifesto', 1,
    'inventario', (
      select jsonb_build_object(
        'id', i.id, 'prova_id', i.prova_id, 'documento_id', i.documento_id,
        'documento_sha256', i.documento_sha256, 'total_paginas', i.total_paginas,
        'quantidade_declarada', i.quantidade_declarada,
        'versao_regra', i.versao_regra, 'estado', i.estado
      )
      from public.banca_dna_inventarios i
      where i.id = p_inventario
    ),
    'numeros', coalesce((
      select jsonb_agg(it.numero order by it.numero)
      from public.banca_dna_inventario_itens it
      where it.inventario_id = p_inventario
    ), '[]'::jsonb),
    'confirmacoes', coalesce((
      select jsonb_agg(jsonb_build_object(
        'id', c.id, 'modalidade', c.modalidade,
        'pagina_inicial', c.pagina_inicial, 'pagina_final', c.pagina_final,
        'evidencia_pagina', c.evidencia_pagina, 'evidencia', c.evidencia,
        'formato', c.formato, 'versao_regra', c.versao_regra,
        'documento_sha256', c.documento_sha256,
        'confirmado_por', c.confirmado_por,
        'numeros', (
          select jsonb_agg(ci.numero order by ci.numero)
          from public.banca_dna_confirmacao_itens ci
          where ci.confirmacao_id = c.id
        ),
        'atestada_multipagina', (
          select a.multipagina_completa
          from public.banca_dna_confirmacao_atestacoes a
          where a.confirmacao_id = c.id
        )
      ) order by c.id)
      from public.banca_dna_confirmacoes_formato c
      where c.inventario_id = p_inventario and c.estado = 'active'
    ), '[]'::jsonb),
    'evidencias', coalesce((
      select jsonb_agg(jsonb_build_object(
        'id', e.id, 'confirmacao_id', e.confirmacao_id, 'numero', e.numero,
        'parte', e.parte, 'fragmento', e.fragmento,
        'pagina_pdf', e.pagina_pdf, 'pagina_impressa', e.pagina_impressa,
        'trecho', e.trecho
      ) order by e.confirmacao_id, e.numero, e.parte, e.fragmento)
      from public.banca_dna_confirmacao_evidencias e
      join public.banca_dna_confirmacoes_formato c on c.id = e.confirmacao_id
      where c.inventario_id = p_inventario and c.estado = 'active'
    ), '[]'::jsonb),
    'decisoes_conflito', coalesce((
      select jsonb_agg(jsonb_build_object(
        'conflito_id', d.conflito_id, 'numero', d.numero,
        'confirmacao_ids_aceitas', to_jsonb(d.confirmacao_ids_aceitas),
        'confirmacao_ids_rejeitadas', to_jsonb(d.confirmacao_ids_rejeitadas),
        'decidido_por', d.decidido_por
      ) order by d.conflito_id)
      from public.banca_dna_conflito_decisoes_integridade d
      where d.inventario_id = p_inventario
    ), '[]'::jsonb)
  );
$$;

create function public.banca_dna_gerar_manifesto_decisoes(p_inventario uuid)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, pg_temp
as $$
declare
  v_admin uuid := public.banca_dna_exigir_admin();
  v_prova uuid;
  v_estado text;
  v_payload jsonb;
  v_hash text;
  v_manifesto uuid;
begin
  select i.prova_id into v_prova
  from public.banca_dna_inventarios i
  where i.id = p_inventario;
  if not found then
    raise exception 'Inventario documental nao encontrado' using errcode = 'P0002';
  end if;

  perform 1 from public.banca_provas_historicas where id = v_prova for update;
  select i.estado into v_estado
  from public.banca_dna_inventarios i
  where i.id = p_inventario
  for update;

  if v_estado is distinct from 'active' then
    raise exception 'Inventario documental nao esta ativo' using errcode = '23514';
  end if;
  if not public.banca_dna_cobertura_completa_interna(p_inventario) then
    raise exception 'Cobertura documental incompleta; manifesto nao gerado'
      using errcode = '23514';
  end if;

  v_payload := public.banca_dna_manifesto_payload_interno(p_inventario);
  v_hash := encode(extensions.digest(convert_to(v_payload::text, 'UTF8'), 'sha256'), 'hex');

  select m.id into v_manifesto
  from public.banca_dna_manifestos_decisoes m
  where m.inventario_id = p_inventario and m.payload_sha256 = v_hash;
  if found then
    return jsonb_build_object(
      'manifesto_id', v_manifesto, 'payload_sha256', v_hash, 'reutilizado', true
    );
  end if;

  insert into public.banca_dna_manifestos_decisoes
    (inventario_id, payload, payload_sha256, gerado_por)
  values (p_inventario, v_payload, v_hash, v_admin)
  returning id into v_manifesto;

  insert into public.banca_dna_documental_auditoria
    (inventario_id, evento, administrador_id, justificativa)
  values (p_inventario, 'manifesto_decisoes_gerado', v_admin, 'payload_sha256=' || v_hash);

  return jsonb_build_object(
    'manifesto_id', v_manifesto, 'payload_sha256', v_hash, 'reutilizado', false
  );
end;
$$;

create function public.banca_dna_verificar_manifesto_decisoes(p_manifesto uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = pg_catalog, pg_temp
as $$
declare
  v_admin uuid := public.banca_dna_exigir_admin();
  v_manifesto public.banca_dna_manifestos_decisoes%rowtype;
begin
  select m.* into v_manifesto
  from public.banca_dna_manifestos_decisoes m
  where m.id = p_manifesto;
  if not found then
    raise exception 'Manifesto de decisoes nao encontrado' using errcode = 'P0002';
  end if;

  return jsonb_build_object(
    'manifesto_id', v_manifesto.id,
    'payload_sha256', v_manifesto.payload_sha256,
    'integro', encode(extensions.digest(convert_to(v_manifesto.payload::text, 'UTF8'), 'sha256'), 'hex')
      = v_manifesto.payload_sha256,
    'atual', public.banca_dna_manifesto_payload_interno(v_manifesto.inventario_id)
      = v_manifesto.payload
  );
end;
$$;

revoke all on function public.banca_dna_manifesto_payload_interno(uuid),
  public.banca_dna_gerar_manifesto_decisoes(uuid),
  public.banca_dna_verificar_manifesto_decisoes(uuid)
  from public, anon, authenticated, service_role;
grant execute on function public.banca_dna_gerar_manifesto_decisoes(uuid),
  public.banca_dna_verificar_manifesto_decisoes(uuid)
  to authenticated;

notify pgrst, 'reload schema';
