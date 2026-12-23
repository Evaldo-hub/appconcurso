-- Auth and Storage are synthetic; run only on a disposable PostgreSQL database
-- whose user and port match app.dna_expected_user and app.dna_expected_port.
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
  ('a1000000-0000-4000-8000-000000000001'),
  ('a1000000-0000-4000-8000-000000000002');
insert into public.administradores (usuario_id)
values ('a1000000-0000-4000-8000-000000000001');
insert into public.banca_provas_historicas (id, banca, prova_arquivo_path)
values ('a2000000-0000-4000-8000-000000000001', 'Fixture atestacao', 'fixture.pdf');
insert into storage.objects (bucket_id, name) values
  ('banca-dna-historicos', 'a2000000-0000-4000-8000-000000000001/versions/a3000000-0000-4000-8000-000000000001/prova.pdf');
select set_config('request.jwt.claim.sub', 'a1000000-0000-4000-8000-000000000001', true);

do $test$
declare
  v_prova constant uuid := 'a2000000-0000-4000-8000-000000000001';
  v_doc constant uuid := 'a3000000-0000-4000-8000-000000000001';
  v_inventario uuid;
  v_confirmacao uuid;
  v_evidencias jsonb;
  v_count integer;
begin
  if has_function_privilege('anon', 'public.banca_dna_listar_atestacoes_multipagina(uuid[])', 'EXECUTE')
      or has_function_privilege('service_role', 'public.banca_dna_listar_atestacoes_multipagina(uuid[])', 'EXECUTE')
      or not has_function_privilege('authenticated', 'public.banca_dna_listar_atestacoes_multipagina(uuid[])', 'EXECUTE') then
    raise exception 'Unexpected attestation-list privileges';
  end if;
  perform public.banca_dna_registrar_versao_documento(
    v_doc, v_prova, 'prova', 'prova.pdf',
    v_prova::text || '/versions/' || v_doc::text || '/prova.pdf', repeat('a', 64), 100
  );
  v_inventario := public.banca_dna_registrar_inventario(
    v_doc, repeat('a', 64), 'Inventario sintetico', 'https://example.test/prova.pdf',
    2, 1, array[1], 1, 'Questao conferida', 'test-v1', '[]'::jsonb
  );
  select jsonb_agg(jsonb_build_object(
    'numero', 1, 'parte', p.parte, 'fragmento', 1,
    'pagina_pdf', case when p.parte = 'enunciado' then 1 else 2 end,
    'trecho', 'Evidencia sintetica ' || p.parte
  ) order by p.parte) into v_evidencias
  from unnest(array['enunciado', 'alternativa_A', 'alternativa_B',
    'alternativa_C', 'alternativa_D', 'alternativa_E']::text[]) p(parte);
  v_confirmacao := public.banca_dna_confirmar_formato(
    v_inventario, repeat('a', 64), 'questao', array[1], 1, 2, 1,
    'Conferencia sintetica', 'multipla_escolha_ae', 'test-v1', v_evidencias
  );

  select count(*) into v_count
  from public.banca_dna_listar_atestacoes_multipagina(array[v_prova]) a
  where a.confirmacao_id = v_confirmacao and a.inventario_id = v_inventario
    and a.numeros = array[1] and jsonb_array_length(a.evidencias) = 6
    and a.evidencias @> '[{"numero":1,"parte":"enunciado","fragmento":1,"pagina_pdf":1}]'::jsonb
    and a.evidencias @> '[{"numero":1,"parte":"alternativa_E","fragmento":1,"pagina_pdf":2}]'::jsonb;
  if v_count <> 1 then raise exception 'Expected confirmation with all six evidences'; end if;
  if exists (
    select 1 from public.banca_dna_listar_atestacoes_multipagina(
      array['a2000000-0000-4000-8000-000000000002'::uuid]
    )
  ) then raise exception 'Confirmation leaked outside requested proof'; end if;
  begin
    perform public.banca_dna_listar_atestacoes_multipagina(array[v_prova, v_prova]);
    raise exception 'Duplicate proof identifiers were accepted';
  exception when invalid_parameter_value then null; end;
  begin
    perform public.banca_dna_listar_atestacoes_multipagina(null::uuid[]);
    raise exception 'Null proof list was accepted';
  exception when invalid_parameter_value then null; end;
  begin
    perform public.banca_dna_listar_atestacoes_multipagina('{}'::uuid[]);
    raise exception 'Empty proof list was accepted';
  exception when invalid_parameter_value then null; end;
  begin
    perform public.banca_dna_listar_atestacoes_multipagina(array[v_prova, null::uuid]);
    raise exception 'Null proof identifier was accepted';
  exception when invalid_parameter_value then null; end;
  begin
    perform public.banca_dna_listar_atestacoes_multipagina(
      array(select gen_random_uuid() from generate_series(1, 51))
    );
    raise exception 'Oversized proof list was accepted';
  exception when invalid_parameter_value then null; end;
  perform set_config('request.jwt.claim.sub', 'a1000000-0000-4000-8000-000000000002', true);
  begin
    perform public.banca_dna_listar_atestacoes_multipagina(array[v_prova]);
    raise exception 'Non-administrator listed attestations';
  exception when insufficient_privilege then null; end;
  perform set_config('request.jwt.claim.sub', '', true);
  begin
    perform public.banca_dna_listar_atestacoes_multipagina(array[v_prova]);
    raise exception 'Missing identity listed attestations';
  exception when insufficient_privilege then null; end;
  perform set_config('request.jwt.claim.sub', 'a1000000-0000-4000-8000-000000000001', true);
  perform public.banca_dna_atestar_confirmacao_multipagina(v_confirmacao, true, 'Revisao sintetica');
  if exists (select 1 from public.banca_dna_listar_atestacoes_multipagina(array[v_prova])) then
    raise exception 'Already attested confirmation is still pending';
  end if;
end;
$test$;

set local role authenticated;
do $authenticated$
begin
  if exists (
    select 1 from public.banca_dna_listar_atestacoes_multipagina(
      array['a2000000-0000-4000-8000-000000000001'::uuid]
    )
  ) then raise exception 'Attested confirmation returned to authenticated caller'; end if;
end;
$authenticated$;
reset role;
rollback;
