-- Synthetic local PostgreSQL test. All fixtures and writes are rolled back.
begin;

insert into auth.users (id) values ('16000000-0000-4000-8000-000000000001');
insert into public.administradores (usuario_id)
values ('16000000-0000-4000-8000-000000000001');
insert into storage.objects (bucket_id, name)
values ('banca-dna-historicos', '36000000-0000-4000-8000-000000000001/prova.pdf');

select set_config('request.jwt.claim.sub', '16000000-0000-4000-8000-000000000001', true);

do $test$
declare
  v_import uuid := '36000000-0000-4000-8000-000000000001';
  v_prova uuid;
  v_documento uuid;
  v_tarefa public.banca_dna_tarefas%rowtype;
  v_item jsonb := jsonb_build_object(
    'numero', 1, 'enunciado', 'Enunciado sintetico',
    'alternativas', jsonb_build_object('A', 'a', 'B', 'b', 'C', 'c', 'D', 'd', 'E', 'e'),
    'disciplina', 'Direito', 'assunto', 'Teste',
    'origem', jsonb_build_object('pagina', 1, 'trecho', 'Enunciado sintetico'),
    'incertezas', '[]'::jsonb
  );
  v_result jsonb;
  v_invalid jsonb;
begin
  perform public.banca_dna_preparar_importacao(v_import, jsonb_build_object(
    'banca', 'Fixture JSON', 'instituicao', 'Instituicao',
    'concurso', 'Concurso', 'ano', 2025, 'cargo', 'Cargo', 'disciplina', 'Direito',
    'prova', jsonb_build_object('nome', 'prova.pdf', 'sha256', repeat('f', 64), 'tamanho', 100),
    'gabarito', null
  ));
  v_prova := public.banca_dna_concluir_importacao(v_import);
  select id into strict v_documento from public.banca_dna_documentos
    where prova_id = v_prova and tipo = 'prova';
  select * into v_tarefa from public.banca_dna_reservar_tarefa('extrair_prova');
  if v_tarefa.prova_id is distinct from v_prova then
    raise exception 'Unexpected task reserved in isolated fixture';
  end if;
  v_result := jsonb_build_object('questoes', jsonb_build_array(v_item), 'gabaritos', '[]'::jsonb);

  foreach v_invalid in array array[
    v_result - 'gabaritos',
    v_result || '{"extra":true}'::jsonb,
    jsonb_set(v_result, '{questoes}', '"not-an-array"'::jsonb),
    '{}'::jsonb,
    '[]'::jsonb,
    jsonb_set(v_result, '{questoes,0}', v_item - 'assunto'),
    jsonb_set(v_result, '{questoes,0}', v_item || '{"extra":true}'::jsonb),
    jsonb_set(v_result, '{questoes,0,origem}', '{"pagina":1}'::jsonb),
    jsonb_set(v_result, '{questoes,0,alternativas}', '{"A":"a","B":"b","C":"c","D":"d"}'::jsonb)
  ] loop
    begin
      perform public.banca_dna_gravar_lote_prova_v2(
        v_tarefa.id, v_tarefa.execucao_id, v_documento, repeat('f', 64),
        1, 1, 1, 'fixture', v_invalid
      );
      raise exception 'Malformed batch unexpectedly accepted: %', v_invalid;
    exception when invalid_parameter_value then
      null;
    end;
  end loop;

  perform public.banca_dna_gravar_lote_prova_v2(
    v_tarefa.id, v_tarefa.execucao_id, v_documento, repeat('f', 64),
    1, 1, 1, 'fixture', v_result
  );
  if (select count(*) from public.banca_dna_lotes_extracao where tarefa_id = v_tarefa.id) <> 1 then
    raise exception 'Valid batch was not persisted exactly once';
  end if;
end;
$test$;

rollback;
