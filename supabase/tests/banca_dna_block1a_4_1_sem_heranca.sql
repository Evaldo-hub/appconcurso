-- Frente 4.1: inventario criado apos substituicao de snapshot nao herda
-- confirmacoes do ciclo anterior. Requer as migrations ate 20261222109001;
-- todas as alteracoes sao revertidas pelo rollback final.
-- Destinos aceitos: projeto de homologacao dna-bancas-block1a-test
-- (iezoljmignjvnpbmlgzc), marcado pela variavel app.dna_ambiente, ou um
-- PostgreSQL descartavel cujo usuario e porta sao informados pelos GUCs
-- app.dna_expected_user e app.dna_expected_port (definidos pelo runner).
do $guard$
begin
  if current_setting('app.dna_ambiente', true) = 'homologacao-iezoljmignjvnpbmlgzc' then
    null;
  elsif session_user is not distinct from current_setting('app.dna_expected_user', true)
      and current_database() = 'postgres'
      and current_setting('port') is not distinct from current_setting('app.dna_expected_port', true) then
    null;
  else
    raise exception 'Destino nao autorizado para o teste 4.1';
  end if;
  if exists (select 1 from auth.users where id = '95000000-0000-4000-8000-000000000001') then
    raise exception 'Fixture sintetica ja existe; abortando sem alterar dados';
  end if;
end;
$guard$;

begin;

insert into auth.users (id) values ('95000000-0000-4000-8000-000000000001');
insert into public.administradores (usuario_id)
values ('95000000-0000-4000-8000-000000000001');
insert into public.banca_provas_historicas (id, banca, prova_arquivo_path)
values ('96000000-0000-4000-8000-000000000001', 'Fixture 4.1', 'fixture.pdf');
insert into storage.objects (bucket_id, name) values
  ('banca-dna-historicos', '96000000-0000-4000-8000-000000000001/versions/97000000-0000-4000-8000-000000000001/prova.pdf'),
  ('banca-dna-historicos', '96000000-0000-4000-8000-000000000001/versions/97000000-0000-4000-8000-000000000002/prova.pdf');

select set_config('request.jwt.claim.sub', '95000000-0000-4000-8000-000000000001', true);
select set_config('request.jwt.claims', '{"sub":"95000000-0000-4000-8000-000000000001","role":"authenticated"}', true);

do $test$
declare
  v_prova constant uuid := '96000000-0000-4000-8000-000000000001';
  v_doc_v1 constant uuid := '97000000-0000-4000-8000-000000000001';
  v_doc_v2 constant uuid := '97000000-0000-4000-8000-000000000002';
  v_inv_v1 uuid;
  v_inv_v2 uuid;
  v_evidencias jsonb;
  v_confirmacoes_v2 integer;
  v_estado_v1 text;
begin
  perform public.banca_dna_registrar_versao_documento(
    v_doc_v1, v_prova, 'prova', 'prova.pdf',
    v_prova::text || '/versions/' || v_doc_v1::text || '/prova.pdf',
    repeat('a', 64), 100
  );

  v_inv_v1 := public.banca_dna_registrar_inventario(
    v_doc_v1, repeat('a', 64), 'Inventario v1', 'https://example.test/prova.pdf',
    1, 1, array[1], 1, 'Questao conferida', 'test-v1', '[]'::jsonb
  );
  select jsonb_agg(jsonb_build_object(
    'numero', 1, 'parte', p.parte, 'fragmento', 1,
    'pagina_pdf', 1, 'trecho', 'Evidencia sintetica ' || p.parte
  ) order by p.parte) into v_evidencias
  from unnest(array['enunciado', 'alternativa_A', 'alternativa_B',
    'alternativa_C', 'alternativa_D', 'alternativa_E']::text[]) p(parte);
  perform public.banca_dna_confirmar_formato(
    v_inv_v1, repeat('a', 64), 'questao', array[1], 1, 1, 1,
    'Conferencia v1', 'multipla_escolha_ae', 'test-v1', v_evidencias
  );
  if not public.banca_dna_cobertura_completa(v_inv_v1) then
    raise exception 'Fixture v1 did not reach full coverage';
  end if;

  perform public.banca_dna_registrar_versao_documento(
    v_doc_v2, v_prova, 'prova', 'prova-v2.pdf',
    v_prova::text || '/versions/' || v_doc_v2::text || '/prova.pdf',
    repeat('b', 64), 100
  );
  perform public.banca_dna_ativar_versao_documento(v_doc_v2);

  select estado into v_estado_v1 from public.banca_dna_inventarios where id = v_inv_v1;
  if v_estado_v1 is distinct from 'review_required' then
    raise exception 'Substitution did not require review of v1 inventory (estado=%)', v_estado_v1;
  end if;

  -- Negativo: confirmacao com hash da versao anterior nao pode valer para v2.
  begin
    perform public.banca_dna_registrar_inventario(
      v_doc_v2, repeat('a', 64), 'Inventario v2 com hash antigo', 'https://example.test/prova.pdf',
      1, 1, array[1], 1, 'Questao conferida', 'test-v1', '[]'::jsonb
    );
    raise exception 'Inventory accepted a stale document hash';
  exception when others then
    null;
  end;

  v_inv_v2 := public.banca_dna_registrar_inventario(
    v_doc_v2, repeat('b', 64), 'Inventario v2', 'https://example.test/prova.pdf',
    1, 1, array[1], 1, 'Questao conferida', 'test-v1', '[]'::jsonb
  );

  if v_inv_v2 = v_inv_v1 then
    raise exception 'New inventory reused the identity of the previous cycle';
  end if;
  if (select documento_sha256 from public.banca_dna_inventarios where id = v_inv_v2)
      <> repeat('b', 64) then
    raise exception 'New inventory is not bound to the new document hash';
  end if;
  if (select estado from public.banca_dna_inventarios where id = v_inv_v1) <> 'superseded' then
    raise exception 'Previous inventory was not superseded';
  end if;

  select count(*) into v_confirmacoes_v2
  from public.banca_dna_confirmacoes_formato where inventario_id = v_inv_v2;
  if v_confirmacoes_v2 <> 0 then
    raise exception 'New inventory inherited % confirmations', v_confirmacoes_v2;
  end if;
  if public.banca_dna_cobertura_completa(v_inv_v2) then
    raise exception 'New inventory reported full coverage without confirmations';
  end if;

  -- O inventario anterior continua auditavel e completo para o seu proprio ciclo.
  if (select count(*) from public.banca_dna_confirmacoes_formato
      where inventario_id = v_inv_v1 and estado = 'active') <> 1 then
    raise exception 'Previous cycle confirmation history was altered';
  end if;
end;
$test$;

rollback;
