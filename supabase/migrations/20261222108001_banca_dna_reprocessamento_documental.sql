-- Explicit human recovery preserves the terminal task and its snapshot.
-- It never reuses extraction batches or changes queue reservation or leases.
create function public.banca_dna_reprocessar_snapshot_documental(
  p_tarefa_anterior uuid,
  p_inventario uuid,
  p_justificativa text
) returns uuid
language plpgsql
security definer
set search_path = pg_catalog, pg_temp
as $$
declare
  v_admin uuid := public.banca_dna_exigir_admin();
  v_prova uuid;
  v_anterior public.banca_dna_tarefas%rowtype;
  v_snapshot public.banca_dna_tarefa_documentos%rowtype;
  v_gabarito public.banca_dna_tarefa_documentos%rowtype;
  v_gabarito_copiado boolean := false;
  v_gabarito_revogado boolean := false;
  v_nova uuid;
begin
  if p_tarefa_anterior is null or p_inventario is null
      or length(coalesce(trim(p_justificativa), '')) not between 1 and 2000
      or coalesce(p_justificativa, '') !~ '[^[:space:]]' then
    raise exception 'Reprocessamento documental invalido' using errcode = '22023';
  end if;

  select t.prova_id into v_prova
  from public.banca_dna_tarefas t
  where t.id = p_tarefa_anterior and t.operacao = 'extrair_prova';
  if not found then
    raise exception 'Tarefa anterior nao encontrada' using errcode = 'P0002';
  end if;

  perform 1 from public.banca_provas_historicas where id = v_prova for update;
  select * into v_anterior
  from public.banca_dna_tarefas
  where id = p_tarefa_anterior and prova_id = v_prova and operacao = 'extrair_prova'
  for update;
  if not found or v_anterior.status not in ('completed', 'failed') then
    raise exception 'A tarefa anterior deve estar em estado terminal' using errcode = '55000';
  end if;
  if exists (
    select 1 from public.banca_dna_tarefas t
    where t.prova_id = v_prova and t.operacao = 'extrair_prova'
      and t.status in ('pending', 'processing')
  ) then
    raise exception 'Ja existe tarefa ativa para a prova' using errcode = '55000';
  end if;

  select * into v_snapshot
  from public.banca_dna_tarefa_documentos s
  where s.tarefa_id = p_tarefa_anterior and s.prova_id = v_prova and s.tipo = 'prova'
  for update;
  if not found then
    raise exception 'Snapshot anterior indisponivel' using errcode = '23514';
  end if;
  perform 1 from public.banca_dna_documentos d
  where d.id = v_snapshot.documento_id and d.prova_id = v_prova and d.tipo = 'prova'
    and d.versao = v_snapshot.documento_versao and d.sha256 = v_snapshot.documento_sha256
    and d.caminho_privado = v_snapshot.caminho_privado
    and d.tamanho_bytes = v_snapshot.tamanho_bytes
  for update;
  if not found or exists (
    select 1 from public.banca_dna_documento_revogacoes r
    where r.documento_id = v_snapshot.documento_id
  ) then
    raise exception 'Snapshot anterior revogado ou divergente' using errcode = '23514';
  end if;
  perform 1 from public.banca_dna_inventarios i
  where i.id = p_inventario and i.prova_id = v_prova
    and i.documento_id = v_snapshot.documento_id
    and i.documento_versao = v_snapshot.documento_versao
    and i.documento_sha256 = v_snapshot.documento_sha256
  for update;
  if not found or public.banca_dna_cobertura_completa_interna(p_inventario) is distinct from true then
    raise exception 'Inventario do snapshot sem cobertura humana valida' using errcode = '23514';
  end if;

  insert into public.banca_dna_tarefas (prova_id, operacao, solicitado_por)
  values (v_prova, 'extrair_prova', v_admin)
  returning id into v_nova;
  insert into public.banca_dna_tarefa_auditoria
    (tarefa_id, status_novo, tentativa, administrador_id)
  values (v_nova, 'pending', 0, v_admin);
  insert into public.banca_dna_tarefa_documentos
    (tarefa_id, prova_id, tipo, documento_id, documento_versao, documento_sha256,
     caminho_privado, tamanho_bytes, inventario_id)
  values (v_nova, v_prova, 'prova', v_snapshot.documento_id, v_snapshot.documento_versao,
    v_snapshot.documento_sha256, v_snapshot.caminho_privado, v_snapshot.tamanho_bytes,
    p_inventario);
  select * into v_gabarito
  from public.banca_dna_tarefa_documentos s
  where s.tarefa_id = p_tarefa_anterior and s.prova_id = v_prova and s.tipo = 'gabarito'
  for update;
  if found then
    perform 1 from public.banca_dna_documentos d
    where d.id = v_gabarito.documento_id and d.prova_id = v_prova and d.tipo = 'gabarito'
      and d.versao = v_gabarito.documento_versao and d.sha256 = v_gabarito.documento_sha256
      and d.caminho_privado = v_gabarito.caminho_privado
      and d.tamanho_bytes = v_gabarito.tamanho_bytes
    for update;
    if not found then
      raise exception 'Snapshot anterior do gabarito divergente' using errcode = '23514';
    end if;
    select exists (
      select 1 from public.banca_dna_documento_revogacoes r
      where r.documento_id = v_gabarito.documento_id
    ) into v_gabarito_revogado;
    if not v_gabarito_revogado then
      insert into public.banca_dna_tarefa_documentos
        (tarefa_id, prova_id, tipo, documento_id, documento_versao, documento_sha256,
         caminho_privado, tamanho_bytes)
      values (v_nova, v_prova, 'gabarito', v_gabarito.documento_id,
        v_gabarito.documento_versao, v_gabarito.documento_sha256,
        v_gabarito.caminho_privado, v_gabarito.tamanho_bytes);
      v_gabarito_copiado := true;
    end if;
  end if;
  insert into public.banca_dna_documental_auditoria
    (inventario_id, documento_id, evento, administrador_id, justificativa, detalhes)
  values (p_inventario, v_snapshot.documento_id, 'inventario_vinculado_tarefa',
    v_admin, trim(p_justificativa),
    jsonb_build_object('tarefa_id', v_nova, 'tarefa_anterior_id', p_tarefa_anterior,
      'documento_versao', v_snapshot.documento_versao, 'origem', 'reprocessamento_humano',
      'gabarito_copiado', v_gabarito_copiado, 'gabarito_anterior_revogado', v_gabarito_revogado));
  return v_nova;
end;
$$;

create function public.banca_dna_listar_inventarios_reprocessamento(p_tarefas uuid[])
returns table (
  tarefa_id uuid, prova_id uuid, documento_id uuid, documento_versao integer,
  documento_sha256 text, inventario_id uuid, inventario_estado text, cobertura_completa boolean
)
language plpgsql
stable
security definer
set search_path = pg_catalog, pg_temp
as $$
declare
  v_admin uuid := public.banca_dna_exigir_admin();
begin
  if p_tarefas is null or cardinality(p_tarefas) not between 1 and 500
      or array_position(p_tarefas, null) is not null
      or cardinality(p_tarefas) <> (select count(distinct id) from unnest(p_tarefas) ids(id)) then
    raise exception 'Lista de tarefas invalida' using errcode = '22023';
  end if;
  return query
  select t.id, t.prova_id, s.documento_id, s.documento_versao, s.documento_sha256,
    i.id, i.estado, public.banca_dna_cobertura_completa_interna(i.id)
  from public.banca_dna_tarefas t
  join public.banca_dna_tarefa_documentos s on s.tarefa_id = t.id
    and s.prova_id = t.prova_id and s.tipo = 'prova'
  join public.banca_dna_inventarios i on i.prova_id = s.prova_id
    and i.documento_id = s.documento_id and i.documento_versao = s.documento_versao
    and i.documento_sha256 = s.documento_sha256
  where t.id = any(p_tarefas) and t.operacao = 'extrair_prova'
    and t.status in ('completed', 'failed')
  order by t.id, i.confirmado_em desc, i.id;
end;
$$;

revoke all on function public.banca_dna_reprocessar_snapshot_documental(uuid, uuid, text)
  from public, anon, authenticated, service_role;
grant execute on function public.banca_dna_reprocessar_snapshot_documental(uuid, uuid, text)
  to authenticated;
revoke all on function public.banca_dna_listar_inventarios_reprocessamento(uuid[])
  from public, anon, authenticated, service_role;
grant execute on function public.banca_dna_listar_inventarios_reprocessamento(uuid[])
  to authenticated;

notify pgrst, 'reload schema';
