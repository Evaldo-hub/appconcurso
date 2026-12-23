-- COD-01: revogacao documental idempotente.
-- Incremental: substitui a versao de 20261222100001 (que retornava void e falhava com 23505
-- em chamada repetida, revertendo a transacao inteira).
--
-- Regra: a revogacao e serializada pelo lock FOR UPDATE do documento e da prova.
-- Primeira chamada efetiva grava a revogacao e executa os efeitos.
-- Chamada repetida (sequencial ou concorrente) retorna a revogacao existente sem
-- criar linha, auditoria ou alterar tarefas e corrente.

drop function public.banca_dna_revogar_documento(uuid, text);

create function public.banca_dna_revogar_documento(p_documento uuid, p_justificativa text)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, pg_temp
as $$
declare
  v_admin uuid := public.banca_dna_exigir_admin();
  v_prova uuid;
  v_existente public.banca_dna_documento_revogacoes%rowtype;
  v_tarefa record;
begin
  if length(coalesce(trim(p_justificativa), '')) not between 1 and 2000 then
    raise exception 'Justificativa obrigatoria' using errcode = '22023';
  end if;

  select prova_id into v_prova from public.banca_dna_documentos where id = p_documento;
  if not found then raise exception 'Documento nao encontrado' using errcode = 'P0002'; end if;

  perform 1 from public.banca_provas_historicas where id = v_prova for update;
  perform 1 from public.banca_dna_documentos where id = p_documento for update;

  select * into v_existente from public.banca_dna_documento_revogacoes where documento_id = p_documento;
  if found then
    return jsonb_build_object(
      'status', 'ja_revogado',
      'documento_id', v_existente.documento_id,
      'justificativa', v_existente.justificativa,
      'revogado_por', v_existente.revogado_por,
      'revogado_em', v_existente.revogado_em
    );
  end if;

  insert into public.banca_dna_documento_revogacoes(documento_id, justificativa, revogado_por)
  values (p_documento, trim(p_justificativa), v_admin)
  returning * into v_existente;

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

  return jsonb_build_object(
    'status', 'revogado',
    'documento_id', v_existente.documento_id,
    'justificativa', v_existente.justificativa,
    'revogado_por', v_existente.revogado_por,
    'revogado_em', v_existente.revogado_em
  );
end;
$$;

revoke all on function public.banca_dna_revogar_documento(uuid, text) from public, anon, service_role;
grant execute on function public.banca_dna_revogar_documento(uuid, text) to authenticated;
