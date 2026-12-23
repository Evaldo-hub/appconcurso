-- Replaces the hardening write RPC without changing its authorization,
-- snapshot, lease, validation, idempotency, or persistence contract.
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
        then p_resultado - array['questoes', 'gabaritos'] <> '{}'::jsonb else true end)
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
          then v_item - array['numero', 'enunciado', 'alternativas', 'disciplina', 'assunto', 'origem', 'incertezas']
            <> '{}'::jsonb else true end)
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
          then (v_item->'origem') - array['pagina', 'trecho'] <> '{}'::jsonb else true end)
        or not (v_item->'origem' ?& array['pagina', 'trecho'])
        or coalesce(v_item->'origem'->>'pagina', '') !~ '^[1-9][0-9]{0,3}$'
        or (v_item->'origem'->>'pagina')::integer not between p_inicio and p_fim
        or jsonb_typeof(v_item->'origem'->'trecho') is distinct from 'string'
        or length(trim(v_item->'origem'->>'trecho')) not between 1 and 2000
        or jsonb_typeof(v_item->'alternativas') is distinct from 'object'
        or (case when jsonb_typeof(v_item->'alternativas') = 'object'
          then (v_item->'alternativas') - array['A', 'B', 'C', 'D', 'E'] <> '{}'::jsonb else true end)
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

notify pgrst, 'reload schema';
