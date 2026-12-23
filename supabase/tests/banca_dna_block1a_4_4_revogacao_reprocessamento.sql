-- Frente 4.4: intercalacoes entre revogacao de documento e reprocessamento humano.
-- Ambas as funcoes bloqueiam primeiro a prova (FOR UPDATE em banca_provas_historicas)
-- e depois documentos/tarefas, na mesma ordem. Este script valida os resultados
-- sequenciais dessa serializacao: reprocessamento antes de revogacao, e revogacao
-- antes de reprocessamento. Nao prova corrida entre duas sessoes simultaneas.
-- Requer migrations ate 20261222110001; todas as alteracoes sao revertidas pelo rollback final.
-- Destinos aceitos: projeto de homologacao dna-bancas-block1a-test (iezoljmignjvnpbmlgzc),
-- marcado pela variavel app.dna_ambiente definida na mesma sessao antes deste script.
do $guard$
begin
  if current_setting('app.dna_ambiente', true) = 'homologacao-iezoljmignjvnpbmlgzc' then
    null;
  else
    raise exception 'Destino nao autorizado para o teste 4.4';
  end if;
  if exists (select 1 from auth.users where id = '94000000-0000-4000-8000-000000000001') then
    raise exception 'Fixture sintetica ja existe; abortando sem alterar dados';
  end if;
end;
$guard$;

begin;

insert into auth.users (id) values ('94000000-0000-4000-8000-000000000001');
insert into public.administradores (usuario_id)
values ('94000000-0000-4000-8000-000000000001');
insert into public.banca_provas_historicas (id, banca, prova_arquivo_path)
values ('94000000-0000-4000-8000-000000000002', 'Fixture 4.4', 'fixture.pdf');
insert into storage.objects (bucket_id, name) values
  ('banca-dna-historicos', '94000000-0000-4000-8000-000000000002/versions/94000000-0000-4000-8000-000000000003/prova.pdf'),
  ('banca-dna-historicos', '94000000-0000-4000-8000-000000000002/versions/94000000-0000-4000-8000-000000000004/gabarito.pdf');

select set_config('request.jwt.claim.sub', '94000000-0000-4000-8000-000000000001', true);
select set_config('request.jwt.claims', '{"sub":"94000000-0000-4000-8000-000000000001","role":"authenticated"}', true);

do $test$
declare
  v_prova constant uuid := '94000000-0000-4000-8000-000000000002';
  v_admin constant uuid := '94000000-0000-4000-8000-000000000001';
  v_doc constant uuid := '94000000-0000-4000-8000-000000000003';
  v_gab constant uuid := '94000000-0000-4000-8000-000000000004';
  v_hash constant text := repeat('e', 64);
  v_t1 uuid;
  v_t2 uuid;
  v_inv uuid;
  v_evid jsonb;
  v_job public.banca_dna_tarefas%rowtype;
  v_status text;
  v_attempt integer;
  v_count integer;
begin
  perform public.banca_dna_registrar_versao_documento(
    v_doc, v_prova, 'prova', 'prova.pdf',
    v_prova::text || '/versions/' || v_doc::text || '/prova.pdf', v_hash, 100
  );
  perform public.banca_dna_registrar_versao_documento(
    v_gab, v_prova, 'gabarito', 'gabarito.pdf',
    v_prova::text || '/versions/' || v_gab::text || '/gabarito.pdf', repeat('f', 64), 100
  );
  v_t1 := public.banca_dna_solicitar_extracao(v_prova);
  v_inv := public.banca_dna_registrar_inventario(
    v_doc, v_hash, 'Inventario 4.4', 'https://example.test/prova.pdf',
    1, 1, array[1], 1, 'Questao conferida', 'test-v1', '[]'::jsonb
  );
  select jsonb_agg(jsonb_build_object(
    'numero', 1, 'parte', p.parte, 'fragmento', 1,
    'pagina_pdf', 1, 'trecho', 'Evidencia sintetica ' || p.parte
  ) order by p.parte) into v_evid
  from unnest(array['enunciado', 'alternativa_A', 'alternativa_B',
    'alternativa_C', 'alternativa_D', 'alternativa_E']::text[]) p(parte);
  perform public.banca_dna_confirmar_formato(
    v_inv, v_hash, 'questao', array[1], 1, 1, 1,
    'Conferencia 4.4', 'multipla_escolha_ae', 'test-v1', v_evid
  );

  -- Tarefa T1 chega a terminal (failed) apos tres falhas.
  for v_attempt in 1..3 loop
    v_job := public.banca_dna_reservar_tarefa();
    if v_job.id is distinct from v_t1 then
      raise exception 'Unexpected task reserved in fixture';
    end if;
    v_status := public.banca_dna_finalizar_tarefa(v_t1, v_job.execucao_id, 'FIXTURE_ERROR');
  end loop;
  if v_status <> 'failed' then raise exception 'T1 did not reach failed state'; end if;

  -- Cenario A: reprocessamento antes da revogacao cria T2 pendente com snapshot e gabarito.
  v_t2 := public.banca_dna_reprocessar_snapshot_documental(v_t1, v_inv, 'Reprocessamento 4.4');
  if not exists (
    select 1 from public.banca_dna_tarefas t
    where t.id = v_t2 and t.status = 'pending' and t.prova_id = v_prova
  ) then raise exception 'Reprocessing did not create a pending task'; end if;
  if (select count(*) from public.banca_dna_tarefa_documentos s
      where s.tarefa_id = v_t2 and s.documento_id in (v_doc, v_gab)) <> 2 then
    raise exception 'Reprocessed task did not carry prova and gabarito snapshots';
  end if;

  -- Cenario B: revogacao com T2 pendente cancela T2 e preserva T1 e o historico.
  perform public.banca_dna_revogar_documento(v_doc, 'Revogacao 4.4');
  if not exists (
    select 1 from public.banca_dna_tarefas t
    where t.id = v_t2 and t.status = 'failed' and t.ultimo_erro = 'DOCUMENT_REVOKED'
      and t.execucao_id is null and t.lease_ate is null
  ) then raise exception 'Pending task was not failed by revocation'; end if;
  if not exists (
    select 1 from public.banca_dna_tarefa_revisoes_documentais r
    where r.tarefa_id = v_t2 and r.documento_id = v_doc and r.codigo = 'DOCUMENTO_REVOGADO'
  ) then raise exception 'Revocation review was not recorded for the pending task'; end if;
  if not exists (
    select 1 from public.banca_dna_tarefa_auditoria a
    where a.tarefa_id = v_t2 and a.status_anterior = 'pending' and a.status_novo = 'failed'
      and a.erro = 'DOCUMENT_REVOKED' and a.administrador_id = v_admin
  ) then raise exception 'Revocation of pending task was not audited'; end if;
  if not exists (
    select 1 from public.banca_dna_tarefas t
    where t.id = v_t1 and t.status = 'failed'
  ) or (select count(*) from public.banca_dna_tarefa_documentos s
        where s.tarefa_id = v_t1) <> 2 then
    raise exception 'Terminal task T1 or its snapshot was altered by revocation';
  end if;

  -- Cenario C: reprocessamento de T1 apos revogacao e recusado; nenhuma tarefa nova.
  select count(*) into v_count from public.banca_dna_tarefas where prova_id = v_prova;
  begin
    perform public.banca_dna_reprocessar_snapshot_documental(v_t1, v_inv, 'Pos-revogacao');
    raise exception 'Reprocessing accepted a revoked snapshot after revocation';
  exception when sqlstate '23514' then
    if sqlerrm not like 'Snapshot anterior revogado%' then raise; end if;
  end;
  if (select count(*) from public.banca_dna_tarefas where prova_id = v_prova) <> v_count then
    raise exception 'Refused reprocessing still created a task';
  end if;

  -- Cenario D: T2 (failed por revogacao) tambem nao pode ser reprocessada com snapshot revogado.
  begin
    perform public.banca_dna_reprocessar_snapshot_documental(v_t2, v_inv, 'Reprocessar T2');
    raise exception 'Reprocessing accepted task T2 with a revoked snapshot';
  exception when sqlstate '23514' then null;
  end;

  -- Cenario E: nenhuma tarefa ativa com snapshot revogado pode ser reservada.
  v_job := public.banca_dna_reservar_tarefa();
  if v_job.id is not null and v_job.id = v_t2 then
    raise exception 'Revoked pending task was reserved';
  end if;

  -- Cenario F: revogacao sem tarefa pendente nao altera tarefas terminais e audita a revogacao.
  perform public.banca_dna_revogar_documento(v_gab, 'Gabarito revogado 4.4');
  if not exists (
    select 1 from public.banca_dna_documental_auditoria a
    where a.documento_id = v_gab and a.evento = 'documento_versao_revogada'
      and a.administrador_id = v_admin
  ) then raise exception 'Gabarito revocation was not audited'; end if;
end;
$test$;

rollback;
