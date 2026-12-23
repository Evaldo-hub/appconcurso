-- Synthetic recovery regression. Requires the disposable local harness and
-- migrations through 20261222108001; all fixture changes are rolled back.
do $guard$
begin
  if session_user is distinct from current_setting('app.dna_expected_user', true)
      or current_database() <> 'postgres'
      or current_setting('port') is distinct from current_setting('app.dna_expected_port', true) then
    raise exception 'Expected the disposable PostgreSQL target named by app.dna_expected_user/app.dna_expected_port';
  end if;
end;
$guard$;

begin;

insert into auth.users (id) values
  ('91000000-0000-4000-8000-000000000001'),
  ('91000000-0000-4000-8000-000000000002');
insert into public.administradores (usuario_id)
values ('91000000-0000-4000-8000-000000000001');
insert into public.banca_provas_historicas (id, banca, prova_arquivo_path)
values ('92000000-0000-4000-8000-000000000001', 'Fixture reprocessamento', 'fixture.pdf');
insert into storage.objects (bucket_id, name) values
  ('banca-dna-historicos', '92000000-0000-4000-8000-000000000001/versions/93000000-0000-4000-8000-000000000001/prova.pdf'),
  ('banca-dna-historicos', '92000000-0000-4000-8000-000000000001/versions/93000000-0000-4000-8000-000000000002/prova.pdf'),
  ('banca-dna-historicos', '92000000-0000-4000-8000-000000000001/versions/93000000-0000-4000-8000-000000000003/gabarito.pdf');

select set_config('request.jwt.claim.sub', '91000000-0000-4000-8000-000000000001', true);

do $test$
declare
  v_prova constant uuid := '92000000-0000-4000-8000-000000000001';
  v_doc constant uuid := '93000000-0000-4000-8000-000000000001';
  v_doc_novo constant uuid := '93000000-0000-4000-8000-000000000002';
  v_gabarito constant uuid := '93000000-0000-4000-8000-000000000003';
  v_admin constant uuid := '91000000-0000-4000-8000-000000000001';
  v_task uuid;
  v_nova uuid;
  v_inventario uuid;
  v_job public.banca_dna_tarefas%rowtype;
  v_evidencias jsonb;
  v_status text;
  v_attempt integer;
begin
  if has_function_privilege('anon',
      'public.banca_dna_reprocessar_snapshot_documental(uuid,uuid,text)', 'EXECUTE')
      or has_function_privilege('service_role',
        'public.banca_dna_reprocessar_snapshot_documental(uuid,uuid,text)', 'EXECUTE')
      or not has_function_privilege('authenticated',
        'public.banca_dna_reprocessar_snapshot_documental(uuid,uuid,text)', 'EXECUTE') then
    raise exception 'Unexpected reprocessing privileges';
  end if;

  perform public.banca_dna_registrar_versao_documento(
    v_doc, v_prova, 'prova', 'prova.pdf',
    v_prova::text || '/versions/' || v_doc::text || '/prova.pdf',
    repeat('a', 64), 100
  );
  perform public.banca_dna_registrar_versao_documento(
    v_gabarito, v_prova, 'gabarito', 'gabarito.pdf',
    v_prova::text || '/versions/' || v_gabarito::text || '/gabarito.pdf',
    repeat('c', 64), 100
  );
  v_task := public.banca_dna_solicitar_extracao(v_prova);
  v_inventario := public.banca_dna_registrar_inventario(
    v_doc, repeat('a', 64), 'Inventario sintetico', 'https://example.test/prova.pdf',
    1, 1, array[1], 1, 'Questao conferida', 'test-v1', '[]'::jsonb
  );
  select jsonb_agg(jsonb_build_object(
    'numero', 1, 'parte', p.parte, 'fragmento', 1,
    'pagina_pdf', 1, 'trecho', 'Evidencia sintetica ' || p.parte
  ) order by p.parte) into v_evidencias
  from unnest(array['enunciado', 'alternativa_A', 'alternativa_B',
    'alternativa_C', 'alternativa_D', 'alternativa_E']::text[]) p(parte);
  perform public.banca_dna_confirmar_formato(
    v_inventario, repeat('a', 64), 'questao', array[1], 1, 1, 1,
    'Conferencia sintetica', 'multipla_escolha_ae', 'test-v1', v_evidencias
  );
  if exists (select 1 from public.banca_dna_listar_inventarios_reprocessamento(array[v_task])) then
    raise exception 'Active task was listed as a recovery candidate';
  end if;

  begin
    perform public.banca_dna_reprocessar_snapshot_documental(
      v_task, v_inventario, 'Teste de tarefa ativa'
    );
    raise exception 'Recovery accepted a non-terminal task';
  exception when object_not_in_prerequisite_state then
    null;
  end;
  for v_attempt in 1..3 loop
    v_job := public.banca_dna_reservar_tarefa();
    if v_job.id is distinct from v_task then
      raise exception 'Unexpected task reserved in disposable fixture';
    end if;
    v_status := public.banca_dna_finalizar_tarefa(v_task, v_job.execucao_id, 'FIXTURE_ERROR');
    if v_status <> (case when v_attempt < 3 then 'pending' else 'failed' end) then
      raise exception 'Unexpected fixture failure transition';
    end if;
  end loop;

  perform public.banca_dna_registrar_versao_documento(
    v_doc_novo, v_prova, 'prova', 'prova-v2.pdf',
    v_prova::text || '/versions/' || v_doc_novo::text || '/prova.pdf',
    repeat('b', 64), 100
  );
  perform public.banca_dna_ativar_versao_documento(v_doc_novo);
  if not public.banca_dna_cobertura_completa(v_inventario) then
    raise exception 'Replacement alone invalidated the original inventory';
  end if;
  if not exists (
    select 1 from public.banca_dna_listar_inventarios_reprocessamento(array[v_task]) c
    where c.tarefa_id = v_task and c.prova_id = v_prova and c.documento_id = v_doc
      and c.inventario_id = v_inventario and c.cobertura_completa is true
  ) then raise exception 'Terminal task inventory was not listed'; end if;
  begin
    perform public.banca_dna_listar_inventarios_reprocessamento(array[v_task, v_task]);
    raise exception 'Duplicate task IDs were accepted';
  exception when invalid_parameter_value then null; end;

  perform set_config('request.jwt.claim.sub', '91000000-0000-4000-8000-000000000002', true);
  begin
    perform public.banca_dna_reprocessar_snapshot_documental(v_task, v_inventario, 'Sem permissao');
    raise exception 'Non-administrator reprocessed a task';
  exception when insufficient_privilege then
    null;
  end;
  begin
    perform public.banca_dna_listar_inventarios_reprocessamento(array[v_task]);
    raise exception 'Non-administrator listed recovery candidates';
  exception when insufficient_privilege then null; end;
  perform set_config('request.jwt.claim.sub', v_admin::text, true);
  begin
    perform public.banca_dna_reprocessar_snapshot_documental(v_task, v_inventario, E'\t\n');
    raise exception 'Whitespace-only reason was accepted';
  exception when invalid_parameter_value then
    null;
  end;
  v_nova := public.banca_dna_reprocessar_snapshot_documental(
    v_task, v_inventario, 'Revisao humana sintetica'
  );

  if v_nova = v_task or not exists (
    select 1 from public.banca_dna_tarefas t
    join public.banca_dna_tarefa_documentos s on s.tarefa_id = t.id
    where t.id = v_nova and t.status = 'pending' and t.tentativas = 0
      and t.execucao_id is null and t.lease_ate is null and t.solicitado_por = v_admin
      and s.documento_id = v_doc and s.documento_versao = 1
      and s.documento_sha256 = repeat('a', 64) and s.inventario_id = v_inventario
  ) or not exists (
    select 1 from public.banca_dna_tarefas t
    join public.banca_dna_tarefa_documentos s on s.tarefa_id = t.id
    where t.id = v_task and t.status = 'failed' and t.tentativas = 3
      and s.documento_id = v_doc and s.inventario_id = v_inventario
  ) or exists (
    select 1 from public.banca_dna_lotes_extracao where tarefa_id = v_nova
  ) or not exists (
    select 1 from public.banca_dna_tarefa_documentos s
    where s.tarefa_id = v_nova and s.tipo = 'gabarito' and s.documento_id = v_gabarito
  ) or not exists (
    select 1 from public.banca_dna_documental_auditoria a
    where a.inventario_id = v_inventario and a.administrador_id = v_admin
      and a.evento = 'inventario_vinculado_tarefa'
      and a.detalhes->>'tarefa_id' = v_nova::text
      and a.detalhes->>'tarefa_anterior_id' = v_task::text
      and a.detalhes->>'gabarito_copiado' = 'true'
  ) then
    raise exception 'Recovery did not preserve the old snapshot, history, or audit';
  end if;

  begin
    perform public.banca_dna_reprocessar_snapshot_documental(
      v_task, v_inventario, 'Duplicacao ativa'
    );
    raise exception 'Recovery accepted a second active task';
  exception when object_not_in_prerequisite_state then
    null;
  end;
  perform public.banca_dna_revogar_documento(v_gabarito, 'Gabarito revogado na fixture');
  v_nova := public.banca_dna_reprocessar_snapshot_documental(
    v_task, v_inventario, 'Reprocessamento objetivo sem gabarito revogado'
  );
  if exists (
    select 1 from public.banca_dna_tarefa_documentos s
    where s.tarefa_id = v_nova and s.tipo = 'gabarito'
  ) or not exists (
    select 1 from public.banca_dna_documental_auditoria a
    where a.inventario_id = v_inventario and a.detalhes->>'tarefa_id' = v_nova::text
      and a.detalhes->>'gabarito_copiado' = 'false'
      and a.detalhes->>'gabarito_anterior_revogado' = 'true'
  ) then raise exception 'Revoked optional answer was copied or not audited'; end if;
  perform public.banca_dna_revogar_documento(v_doc, 'Revogacao sintetica');
  begin
    perform public.banca_dna_reprocessar_snapshot_documental(
      v_task, v_inventario, 'Snapshot revogado'
    );
    raise exception 'Recovery accepted a revoked snapshot';
  exception when check_violation then
    null;
  end;
end;
$test$;

set local role authenticated;
select set_config('request.jwt.claim.sub', '91000000-0000-4000-8000-000000000001', true);
do $authenticated$
begin
  begin
    perform public.banca_dna_reprocessar_snapshot_documental(
      '91000000-0000-4000-8000-000000000099',
      '91000000-0000-4000-8000-000000000098', 'Fixture autenticada'
    );
    raise exception 'Unknown task was accepted';
  exception when no_data_found then null; end;
end;
$authenticated$;
select set_config('request.jwt.claim.sub', '91000000-0000-4000-8000-000000000002', true);
do $non_admin$
begin
  begin
    perform public.banca_dna_reprocessar_snapshot_documental(
      '91000000-0000-4000-8000-000000000099',
      '91000000-0000-4000-8000-000000000098', 'Fixture sem permissao'
    );
    raise exception 'Non-administrator executed recovery';
  exception when insufficient_privilege then null; end;
end;
$non_admin$;
reset role;

rollback;
