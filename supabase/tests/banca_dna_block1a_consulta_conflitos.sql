-- Auth and Storage are synthetic; run only on the dedicated disposable cluster.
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
  ('b1000000-0000-4000-8000-000000000001'),
  ('b1000000-0000-4000-8000-000000000002');
insert into public.administradores (usuario_id)
values ('b1000000-0000-4000-8000-000000000001');
insert into public.banca_provas_historicas (id, banca, prova_arquivo_path)
values ('b2000000-0000-4000-8000-000000000001', 'Fixture conflitos', 'fixture.pdf');
insert into storage.objects (bucket_id, name) values
  ('banca-dna-historicos', 'b2000000-0000-4000-8000-000000000001/versions/b3000000-0000-4000-8000-000000000001/prova.pdf');
select set_config('request.jwt.claim.sub', 'b1000000-0000-4000-8000-000000000001', true);

do $test$
declare
  v_prova constant uuid := 'b2000000-0000-4000-8000-000000000001';
  v_doc constant uuid := 'b3000000-0000-4000-8000-000000000001';
  v_inventario uuid;
  v_confirmacao uuid;
  v_conflito uuid;
  v_revisao uuid;
  v_evidencias jsonb;
  v_detalhe record;
begin
  if has_function_privilege('anon', 'public.banca_dna_listar_conflitos_revisao(uuid,integer,integer)', 'EXECUTE')
      or has_function_privilege('service_role', 'public.banca_dna_listar_conflitos_revisao(uuid,integer,integer)', 'EXECUTE')
      or not has_function_privilege('authenticated', 'public.banca_dna_listar_conflitos_revisao(uuid,integer,integer)', 'EXECUTE') then
    raise exception 'Unexpected conflict-list privileges';
  end if;
  perform public.banca_dna_registrar_versao_documento(
    v_doc, v_prova, 'prova', 'prova.pdf',
    v_prova::text || '/versions/' || v_doc::text || '/prova.pdf', repeat('a', 64), 100
  );
  v_inventario := public.banca_dna_registrar_inventario(
    v_doc, repeat('a', 64), 'Inventario sintetico', 'https://example.test/prova.pdf',
    1, 1, array[1], 1, 'Questao conferida', 'test-v1', '[]'::jsonb
  );
  select jsonb_agg(jsonb_build_object(
    'numero', 1, 'parte', p.parte, 'fragmento', 1, 'pagina_pdf', 1,
    'trecho', ' Evidencia sintetica ' || p.parte || ' '
  ) order by p.parte) into v_evidencias
  from unnest(array['enunciado', 'alternativa_A', 'alternativa_B',
    'alternativa_C', 'alternativa_D', 'alternativa_E']::text[]) p(parte);
  v_confirmacao := public.banca_dna_confirmar_formato(
    v_inventario, repeat('a', 64), 'questao', array[1], 1, 1, 1,
    'Conferencia sintetica', 'multipla_escolha_ae', 'test-v1', v_evidencias
  );
  v_conflito := public.banca_dna_registrar_conflito(
    v_inventario, 1, v_confirmacao, 'verificacao', 'Conflito sintetico'
  );
  if not exists (
    select 1 from public.banca_dna_listar_conflitos_revisao(null, 50, 0) c
    where c.conflito_id = v_conflito and c.numero = 1 and c.estado = 'open'
      and c.token_revisao is null and c.questoes = '[]'::jsonb
  ) then raise exception 'Open local conflict missing from list'; end if;
  select * into v_detalhe from public.banca_dna_listar_conflitos_revisao(v_conflito, 50, 0);
  if v_detalhe.prova_id is distinct from v_prova
      or jsonb_array_length(v_detalhe.questoes) <> 1
      or v_detalhe.questoes #>> '{0,confirmacoes,0,id}' is distinct from v_confirmacao::text
      or jsonb_array_length(v_detalhe.questoes #> '{0,confirmacoes,0,evidencias}') <> 6
      or v_detalhe.questoes #>> '{0,confirmacoes,0,evidencias,5,trecho}'
        is distinct from ' Evidencia sintetica enunciado ' then
    raise exception 'Conflict detail omitted or altered evidence';
  end if;
  v_revisao := public.banca_dna_revisar_conflito(
    v_conflito, null,
    jsonb_build_array(jsonb_build_object('numero', 1,
      'aceitas', jsonb_build_array(v_confirmacao), 'rejeitadas', '[]'::jsonb)),
    'Revisao sintetica', 'Evidencia conferida'
  );
  select * into v_detalhe from public.banca_dna_listar_conflitos_revisao(v_conflito, 50, 0);
  if v_detalhe.token_revisao is distinct from v_revisao
      or v_detalhe.revisoes #>> '{0,id}' is distinct from v_revisao::text
      or v_detalhe.revisoes #>> '{0,resolucao_anterior_id}' is not null then
    raise exception 'Initial revision reported an incorrect predecessor';
  end if;
  begin
    perform public.banca_dna_listar_conflitos_revisao(null, 51, 0);
    raise exception 'Oversized page was accepted';
  exception when invalid_parameter_value then null; end;
  perform set_config('request.jwt.claim.sub', 'b1000000-0000-4000-8000-000000000002', true);
  begin
    perform public.banca_dna_listar_conflitos_revisao(v_conflito, 50, 0);
    raise exception 'Non-administrator listed conflict';
  exception when insufficient_privilege then null; end;
  perform set_config('request.jwt.claim.sub', '', true);
  begin
    perform public.banca_dna_listar_conflitos_revisao(v_conflito, 50, 0);
    raise exception 'Missing identity listed conflict';
  exception when insufficient_privilege then null; end;
end;
$test$;
rollback;
