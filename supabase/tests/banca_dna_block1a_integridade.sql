-- Regressions for 20261222105001_banca_dna_cobertura_integridade.sql.
-- Requires the synthetic local auth/storage harness and migrations through 105001.
-- Storage rows below are metadata fixtures only; this is not a Supabase environment.
-- Run against the disposable PostgreSQL database; the explicit transaction rolls back all fixtures.
begin;

insert into auth.users (id)
values ('81000000-0000-4000-8000-000000000099');
insert into public.administradores (usuario_id)
values ('81000000-0000-4000-8000-000000000099');
select set_config(
  'request.jwt.claim.sub',
  '81000000-0000-4000-8000-000000000099',
  true
);

do $test$
declare
  v_admin constant uuid := '81000000-0000-4000-8000-000000000099';
  v_case record;
  v_prova uuid;
  v_documento uuid;
  v_gabarito uuid;
  v_documento_v2 constant uuid := '82000000-0000-4000-8000-000000000007';
  v_hash text;
  v_hash_gabarito constant text := repeat('f', 64);
  v_caminho text;
  v_caminho_gabarito text;
  v_task uuid;
  v_job public.banca_dna_tarefas%rowtype;
  v_inventario uuid;
  v_confirmacao uuid;
  v_confirmacao_rejeitada uuid;
  v_conflito record;
  v_conflito_global uuid;
  v_evidencias jsonb;
  v_evidencias_outro jsonb;
  v_decisao text;
  v_resultado jsonb;
  v_q1 jsonb;
  v_q2 jsonb;
  v_conclusao jsonb;
  v_cobertura_review_required boolean;
  v_conflicts integer;
  v_audit_count integer;
begin
  for v_case in
    select * from (values
      ('success',
       '81000000-0000-4000-8000-000000000001'::uuid,
       '82000000-0000-4000-8000-000000000001'::uuid,
       '82000000-0000-4000-8000-000000000002'::uuid),
      ('missing-number',
       '81000000-0000-4000-8000-000000000002'::uuid,
       '82000000-0000-4000-8000-000000000003'::uuid,
       '82000000-0000-4000-8000-000000000004'::uuid),
      ('repeated-number',
       '81000000-0000-4000-8000-000000000003'::uuid,
       '82000000-0000-4000-8000-000000000005'::uuid,
       '82000000-0000-4000-8000-000000000006'::uuid),
      ('revoked-confirmation',
       '81000000-0000-4000-8000-000000000004'::uuid,
       '82000000-0000-4000-8000-000000000008'::uuid,
       '82000000-0000-4000-8000-000000000009'::uuid),
      ('revoked-document',
       '81000000-0000-4000-8000-000000000005'::uuid,
       '82000000-0000-4000-8000-000000000010'::uuid,
       '82000000-0000-4000-8000-000000000011'::uuid)
    ) as cases(test_case, proof_id, document_id, answer_id)
  loop
    v_prova := v_case.proof_id;
    v_documento := v_case.document_id;
    v_gabarito := v_case.answer_id;
    v_hash := case when v_case.test_case = 'success' then repeat('a', 64)
                   when v_case.test_case = 'missing-number' then repeat('b', 64)
                   when v_case.test_case = 'repeated-number' then repeat('c', 64)
                   when v_case.test_case = 'revoked-confirmation' then repeat('e', 64)
                   else repeat('9', 64) end;
    v_caminho := v_prova::text || '/versions/' || v_documento::text || '/prova.pdf';
    v_caminho_gabarito := v_prova::text || '/versions/' || v_gabarito::text || '/gabarito.pdf';

    insert into public.banca_provas_historicas (id, banca, prova_arquivo_path)
    values (v_prova, 'Fixture ' || v_case.test_case, v_caminho);
    insert into storage.objects (bucket_id, name) values
      ('banca-dna-historicos', v_caminho),
      ('banca-dna-historicos', v_caminho_gabarito);

    perform public.banca_dna_registrar_versao_documento(
      v_documento, v_prova, 'prova', 'fixture-prova.pdf',
      v_caminho, v_hash, 100
    );
    perform public.banca_dna_registrar_versao_documento(
      v_gabarito, v_prova, 'gabarito', 'fixture-gabarito.pdf',
      v_caminho_gabarito, v_hash_gabarito, 100
    );

    v_task := public.banca_dna_solicitar_extracao(v_prova);

    begin
      perform public.banca_dna_registrar_inventario(
        v_documento, v_hash, 'Inventario ausente', 'https://example.test/fixture.pdf',
        3, 2, array[1], 1, 'Evidencia sintetica', 'test-v1', '[]'::jsonb
      );
      raise exception 'Inventory accepted a declared number missing from its list';
    exception when invalid_parameter_value then
      null;
    end;
    begin
      perform public.banca_dna_registrar_inventario(
        v_documento, v_hash, 'Inventario repetido', 'https://example.test/fixture.pdf',
        3, 2, array[1, 1], 1, 'Evidencia sintetica', 'test-v1', '[]'::jsonb
      );
      raise exception 'Inventory accepted a repeated question number';
    exception when invalid_parameter_value then
      null;
    end;

    v_inventario := public.banca_dna_registrar_inventario(
      v_documento, v_hash, 'Inventario sintetico', 'https://example.test/fixture.pdf',
      3, 2, array[1, 2], 1, 'Inventario conferido em fixture sintetica',
      'test-v1', '[]'::jsonb
    );
    if not exists (
      select 1
      from public.banca_dna_tarefa_documentos s
      where s.tarefa_id = v_task
        and s.prova_id = v_prova
        and s.documento_id = v_documento
        and s.inventario_id = v_inventario
    ) then
      raise exception 'Inventory registered after task creation was not linked to its snapshot';
    end if;

    select jsonb_agg(jsonb_build_object(
      'numero', n.numero,
      'parte', p.parte,
      'fragmento', 1,
      'pagina_pdf', case
        when v_case.test_case = 'success' and p.parte <> 'enunciado' then 2
        else 1 end,
      'pagina_impressa', case
        when v_case.test_case = 'success' and p.parte <> 'enunciado' then '2'
        else '1' end,
      'trecho', 'Trecho sintetico ' || n.numero || ' ' || p.parte
    ) order by n.numero, p.parte)
    into v_evidencias
    from unnest(array[1, 2]) as n(numero)
    cross join unnest(array[
      'enunciado', 'alternativa_A', 'alternativa_B',
      'alternativa_C', 'alternativa_D', 'alternativa_E'
    ]::text[]) as p(parte);

    v_confirmacao := public.banca_dna_confirmar_formato(
      v_inventario, v_hash, 'documento', array[1, 2],
      1, case when v_case.test_case = 'success' then 2 else 1 end,
      1, 'Conferencia sintetica', 'multipla_escolha_ae', 'test-v1', v_evidencias
    );

    if v_case.test_case = 'success' then
      if public.banca_dna_cobertura_completa(v_inventario) then
        raise exception 'Multipage confirmation was covered without attestation';
      end if;
      begin
        perform public.banca_dna_atestar_confirmacao_multipagina(
          v_confirmacao, false, 'Atestacao negativa de teste'
        );
        raise exception 'False multipage attestation was accepted';
      exception when invalid_parameter_value then
        null;
      end;
      perform public.banca_dna_atestar_confirmacao_multipagina(
        v_confirmacao, true, 'Completude conferida na fixture sintetica'
      );
      if not exists (
        select 1 from public.banca_dna_confirmacao_atestacoes a
        where a.confirmacao_id = v_confirmacao
          and a.multipagina_completa
          and a.atestado_por = v_admin
      ) or not public.banca_dna_cobertura_completa(v_inventario) then
        raise exception 'Valid multipage attestation did not restore coverage';
      end if;

      select jsonb_agg(jsonb_build_object(
        'numero', n.numero, 'parte', p.parte, 'fragmento', 1,
        'pagina_pdf', 1, 'pagina_impressa', '1',
        'trecho', 'Trecho divergente sintetico ' || n.numero || ' ' || p.parte
      ) order by n.numero, p.parte)
      into v_evidencias_outro
      from unnest(array[1, 2]) as n(numero)
      cross join unnest(array['enunciado', 'contexto']::text[]) as p(parte);

      v_confirmacao_rejeitada := public.banca_dna_confirmar_formato(
        v_inventario, v_hash, 'documento', array[1, 2],
        1, 1, 1, 'Formato divergente sintetico',
        'outro', 'test-v1', v_evidencias_outro
      );
      if public.banca_dna_cobertura_completa(v_inventario) then
        raise exception 'Open format conflict did not block coverage';
      end if;
      begin
        perform public.banca_dna_atestar_confirmacao_multipagina(
          v_confirmacao_rejeitada, true, 'Atestacao indevida de pagina unica'
        );
        raise exception 'Single-page confirmation accepted multipage attestation';
      exception when invalid_parameter_value then
        null;
      end;

      select count(*) into v_conflicts
      from public.banca_dna_conflitos_documentais x
      where x.inventario_id = v_inventario and x.estado = 'open';
      if v_conflicts <> 2 then
        raise exception 'Expected one structured conflict for each fixture number';
      end if;
      for v_conflito in
        select x.id
        from public.banca_dna_conflitos_documentais x
        where x.inventario_id = v_inventario and x.estado = 'open'
        order by x.numero
      loop
        v_decisao := jsonb_build_object(
          'aceitas', jsonb_build_array(v_confirmacao::text),
          'rejeitadas', jsonb_build_array(v_confirmacao_rejeitada::text)
        )::text;
        perform public.banca_dna_resolver_conflito(
          v_conflito.id, v_decisao,
          'Decisao sintetica por confirmacao', 'Evidencia sintetica revisada'
        );
      end loop;
      if not public.banca_dna_cobertura_completa(v_inventario) then
        raise exception 'Structured conflict decision did not restore accepted coverage';
      end if;
    elsif not public.banca_dna_cobertura_completa(v_inventario) then
      raise exception 'Single-page A-E confirmation should cover the fixture inventory';
    end if;

    v_job := public.banca_dna_reservar_tarefa();
    if v_job.id is distinct from v_task then
      raise exception 'Reserved task does not match the fixture proof';
    end if;

    v_q1 := jsonb_build_object(
      'numero', 1,
      'enunciado', 'Questao sintetica numero um',
      'alternativas', jsonb_build_object(
        'A', 'Opcao A', 'B', 'Opcao B', 'C', 'Opcao C', 'D', 'Opcao D', 'E', 'Opcao E'
      ),
      'disciplina', null, 'assunto', null,
      'origem', jsonb_build_object('pagina', 1, 'trecho', 'Questao um'),
      'incertezas', '[]'::jsonb
    );
    v_q2 := jsonb_build_object(
      'numero', 2,
      'enunciado', 'Questao sintetica numero dois',
      'alternativas', jsonb_build_object(
        'A', 'Opcao A2', 'B', 'Opcao B2', 'C', 'Opcao C2', 'D', 'Opcao D2', 'E', 'Opcao E2'
      ),
      'disciplina', null, 'assunto', null,
      'origem', jsonb_build_object('pagina', 2, 'trecho', 'Questao dois'),
      'incertezas', '[]'::jsonb
    );
    if v_case.test_case in ('success', 'revoked-confirmation', 'revoked-document') then
      v_resultado := jsonb_build_object(
        'questoes', jsonb_build_array(v_q1, v_q2),
        'gabaritos', '[]'::jsonb
      );
    elsif v_case.test_case = 'missing-number' then
      v_resultado := jsonb_build_object(
        'questoes', jsonb_build_array(v_q1),
        'gabaritos', '[]'::jsonb
      );
    else
      v_resultado := jsonb_build_object(
        'questoes', jsonb_build_array(v_q1, v_q1),
        'gabaritos', '[]'::jsonb
      );
    end if;

    if v_case.test_case = 'revoked-document' then
      perform public.banca_dna_gravar_lote_prova(
        v_task, v_job.execucao_id, v_documento, v_hash,
        1, 3, 3, 'fixture-model', v_resultado
      );
      perform public.banca_dna_revogar_documento(
        v_documento, 'Revogacao sintetica durante execucao'
      );
      if public.banca_dna_cobertura_completa(v_inventario) then
        raise exception 'Revoked document still permits complete coverage';
      end if;
      begin
        perform public.banca_dna_gravar_lote_prova(
          v_task, v_job.execucao_id, v_documento, v_hash,
          1, 3, 3, 'fixture-model', v_resultado
        );
        raise exception 'A batch was accepted after document revocation';
      exception when object_not_in_prerequisite_state then
        null;
      end;
      begin
        perform public.banca_dna_concluir_prova(v_task, v_job.execucao_id);
        raise exception 'Completion was accepted after document revocation';
      exception when object_not_in_prerequisite_state then
        null;
      end;
      if not exists (
        select 1 from public.banca_dna_tarefas t
        where t.id = v_task and t.status = 'failed'
          and t.execucao_id is null and t.lease_ate is null
          and t.ultimo_erro = 'DOCUMENT_REVOKED'
      ) or not exists (
        select 1 from public.banca_dna_tarefa_revisoes_documentais r
        where r.tarefa_id = v_task and r.execucao_id = v_job.execucao_id
          and r.documento_id = v_documento and r.codigo = 'DOCUMENTO_REVOGADO'
      ) or (select count(*) from public.banca_dna_lotes_extracao l
        where l.tarefa_id = v_task and l.execucao_id = v_job.execucao_id) <> 1
      or exists (
        select 1 from public.banca_dna_extracoes_concluidas c where c.tarefa_id = v_task
      ) or exists (
        select 1 from public.banca_questoes_historicas q where q.prova_historica_id = v_prova
      ) then
        raise exception 'Revocation did not preserve the failed execution correctly';
      end if;
      continue;
    end if;

    perform public.banca_dna_gravar_lote_prova(
      v_task, v_job.execucao_id, v_documento, v_hash,
      1, 3, 3, 'fixture-model', v_resultado
    );

    if v_case.test_case = 'success' then
      v_caminho := v_prova::text || '/versions/' || v_documento_v2::text || '/prova.pdf';
      insert into storage.objects (bucket_id, name)
      values ('banca-dna-historicos', v_caminho);
      perform public.banca_dna_registrar_versao_documento(
        v_documento_v2, v_prova, 'prova', 'fixture-prova-v2.pdf',
        v_caminho, repeat('d', 64), 100
      );
      perform public.banca_dna_ativar_versao_documento(v_documento_v2);
      if not public.banca_dna_cobertura_completa(v_inventario) then
        raise exception 'Replacing a document invalidated an intact snapshot inventory';
      end if;
      v_conclusao := public.banca_dna_concluir_prova(v_task, v_job.execucao_id);
      if v_conclusao->>'status' is distinct from 'completed'
          or (v_conclusao->>'totalExtracted')::integer is distinct from 2
          or (select count(*) from public.banca_dna_questoes_proveniencia p
              where p.tarefa_id = v_task and p.execucao_id = v_job.execucao_id) <> 2 then
        raise exception 'A-E extraction did not complete with exact provenance';
      end if;

      begin
        if not public.banca_dna_cobertura_completa(v_inventario) then
          raise exception 'Global-conflict fixture must start with complete coverage';
        end if;
        v_conflito_global := public.banca_dna_registrar_conflito(
          v_inventario, null, null, 'ambiguidade_global',
          'Conflito global sintetico para teste de bloqueio'
        );
        if v_conflito_global is null or public.banca_dna_cobertura_completa(v_inventario) then
          raise exception 'Unresolved global conflict must block complete coverage';
        end if;
        raise exception 'Rollback do conflito global sintetico' using errcode = 'P1235';
      exception when sqlstate 'P1235' then
        null;
      end;

      perform public.banca_dna_revogar_confirmacao(
        v_confirmacao_rejeitada, 'Revogacao sintetica para regressao de estado'
      );
      v_cobertura_review_required := public.banca_dna_cobertura_completa(v_inventario);

      perform public.banca_dna_revogar_documento(
        v_documento_v2, 'Revogacao sintetica da versao dois'
      );
      begin
        perform public.banca_dna_ativar_versao_documento(v_documento_v2);
        raise exception 'Revoked document version was reactivated';
      exception when check_violation then
        null;
      end;

    else
      if v_case.test_case = 'revoked-confirmation' then
        perform public.banca_dna_revogar_confirmacao(
          v_confirmacao, 'Revogacao sintetica antes da conclusao'
        );
        if public.banca_dna_cobertura_completa(v_inventario) then
          raise exception 'Revoked confirmation still permits complete coverage';
        end if;
      end if;
      select count(*) into v_audit_count
      from public.banca_dna_tarefa_auditoria a where a.tarefa_id = v_task;
      begin
        perform public.banca_dna_concluir_prova(v_task, v_job.execucao_id);
        raise exception 'Completion accepted an invalid inventory or question set';
      exception when check_violation then
        if sqlerrm is distinct from (case when v_case.test_case = 'revoked-confirmation'
          then 'Cobertura humana do inventario incompleta ou conflitante'
          else 'Numeros extraidos devem coincidir sem repeticao com o inventario' end) then
          raise;
        end if;
      end;
      if exists (
        select 1 from public.banca_dna_extracoes_concluidas c
        where c.tarefa_id = v_task and c.execucao_id = v_job.execucao_id
      ) or exists (
        select 1 from public.banca_dna_questoes_proveniencia p
        where p.tarefa_id = v_task and p.execucao_id = v_job.execucao_id
      ) or exists (
        select 1 from public.banca_questoes_historicas q
        where q.prova_historica_id = v_prova
      ) then
        raise exception 'Failed set validation left partial extraction data';
      end if;
      if not exists (
        select 1 from public.banca_dna_tarefas t
        where t.id = v_task and t.status = 'processing'
          and t.execucao_id = v_job.execucao_id and t.lease_ate = v_job.lease_ate
      ) or (select count(*) from public.banca_dna_tarefa_auditoria a
        where a.tarefa_id = v_task) <> v_audit_count then
        raise exception 'Failed completion changed the existing lease or task audit';
      end if;
    end if;
  end loop;

  if v_cobertura_review_required then
    raise exception 'Coverage regression: revoked confirmation still reports complete';
  end if;
end;
$test$;

rollback;
