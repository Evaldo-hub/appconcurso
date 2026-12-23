-- Frente 4.2 (modelo atual): cobertura de uma questao exige uma confirmacao
-- unica com todas as partes, sequencia de fragmentos contigua por parte e
-- atestacao humana para confirmacao multipagina. Requer as migrations ate
-- 20261222109001; todas as alteracoes sao revertidas pelo rollback final.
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
    raise exception 'Destino nao autorizado para o teste 4.2';
  end if;
  if exists (select 1 from auth.users where id = '98000000-0000-4000-8000-000000000001') then
    raise exception 'Fixture sintetica ja existe; abortando sem alterar dados';
  end if;
end;
$guard$;

begin;

insert into auth.users (id) values ('98000000-0000-4000-8000-000000000001');
insert into public.administradores (usuario_id)
values ('98000000-0000-4000-8000-000000000001');
insert into public.banca_provas_historicas (id, banca, prova_arquivo_path)
values ('98000000-0000-4000-8000-000000000002', 'Fixture 4.2', 'fixture.pdf');
insert into storage.objects (bucket_id, name) values
  ('banca-dna-historicos', '98000000-0000-4000-8000-000000000002/versions/98000000-0000-4000-8000-000000000003/prova.pdf');

select set_config('request.jwt.claim.sub', '98000000-0000-4000-8000-000000000001', true);
select set_config('request.jwt.claims', '{"sub":"98000000-0000-4000-8000-000000000001","role":"authenticated"}', true);

do $test$
declare
  v_prova constant uuid := '98000000-0000-4000-8000-000000000002';
  v_doc constant uuid := '98000000-0000-4000-8000-000000000003';
  v_hash constant text := repeat('c', 64);
  v_inv uuid;
  v_base jsonb;
  v_conf uuid;
  v_evidencias jsonb;
  v_confirmacoes integer;
begin
  perform public.banca_dna_registrar_versao_documento(
    v_doc, v_prova, 'prova', 'prova.pdf',
    v_prova::text || '/versions/' || v_doc::text || '/prova.pdf',
    v_hash, 100
  );
  v_inv := public.banca_dna_registrar_inventario(
    v_doc, v_hash, 'Inventario 4.2', 'https://example.test/prova.pdf',
    2, 1, array[1], 1, 'Questao conferida', 'test-v1', '[]'::jsonb
  );

  select jsonb_agg(jsonb_build_object(
    'numero', 1, 'parte', p.parte, 'fragmento', 1,
    'pagina_pdf', 1, 'trecho', 'Evidencia sintetica ' || p.parte
  ) order by p.parte) into v_base
  from unnest(array['enunciado', 'alternativa_A', 'alternativa_B',
    'alternativa_C', 'alternativa_D', 'alternativa_E']::text[]) p(parte);

  -- Negativo: parte faltante (alternativa_E) nao pode cobrir a questao.
  begin
    v_evidencias := (select jsonb_agg(e) from jsonb_array_elements(v_base) e
      where e->>'parte' <> 'alternativa_E');
    perform public.banca_dna_confirmar_formato(
      v_inv, v_hash, 'questao', array[1], 1, 2, 1,
      'Conferencia 4.2', 'multipla_escolha_ae', 'test-v1', v_evidencias
    );
    raise exception 'Confirmation accepted a missing alternative';
  exception when sqlstate '22023' then
    if sqlerrm not like 'Falta%' then raise; end if;
  end;

  -- Negativo: lacuna na sequencia de fragmentos do enunciado (1 e 3, sem 2).
  begin
    v_evidencias := v_base || '[{"numero":1,"parte":"enunciado","fragmento":3,"pagina_pdf":1,"trecho":"Fragmento 3"}]'::jsonb;
    perform public.banca_dna_confirmar_formato(
      v_inv, v_hash, 'questao', array[1], 1, 2, 1,
      'Conferencia 4.2', 'multipla_escolha_ae', 'test-v1', v_evidencias
    );
    raise exception 'Confirmation accepted a fragment gap';
  exception when sqlstate '22023' then
    if sqlerrm not like 'Sequencia%' then raise; end if;
  end;

  -- Negativo: fragmento duplicado com trecho diferente na mesma parte.
  begin
    v_evidencias := v_base || '[{"numero":1,"parte":"alternativa_A","fragmento":1,"pagina_pdf":1,"trecho":"Trecho conflitante"}]'::jsonb;
    perform public.banca_dna_confirmar_formato(
      v_inv, v_hash, 'questao', array[1], 1, 2, 1,
      'Conferencia 4.2', 'multipla_escolha_ae', 'test-v1', v_evidencias
    );
    raise exception 'Confirmation accepted a conflicting duplicate fragment';
  exception when sqlstate '22023' then
    if sqlerrm not like 'Sequencia%' then raise; end if;
  end;

  -- Negativo: pagina fora do intervalo confirmado.
  begin
    v_evidencias := v_base || '[{"numero":1,"parte":"enunciado","fragmento":2,"pagina_pdf":3,"trecho":"Pagina fora"}]'::jsonb;
    perform public.banca_dna_confirmar_formato(
      v_inv, v_hash, 'questao', array[1], 1, 2, 1,
      'Conferencia 4.2', 'multipla_escolha_ae', 'test-v1', v_evidencias
    );
    raise exception 'Confirmation accepted a page outside the confirmed range';
  exception when sqlstate '22023' then
    if sqlerrm not like 'Fragmento%' then raise; end if;
  end;

  select count(*) into v_confirmacoes
  from public.banca_dna_confirmacoes_formato where inventario_id = v_inv;
  if v_confirmacoes <> 0 then
    raise exception 'Rejected confirmations were persisted (% rows)', v_confirmacoes;
  end if;

  -- Positivo: enunciado em duas paginas; sem atestacao a questao nao fica coberta.
  v_evidencias := v_base || '[{"numero":1,"parte":"enunciado","fragmento":2,"pagina_pdf":2,"pagina_impressa":"2","trecho":"Continuacao do enunciado"}]'::jsonb;
  v_conf := public.banca_dna_confirmar_formato(
    v_inv, v_hash, 'questao', array[1], 1, 2, 1,
    'Conferencia 4.2', 'multipla_escolha_ae', 'test-v1', v_evidencias
  );
  if public.banca_dna_cobertura_completa(v_inv) then
    raise exception 'Multipage confirmation covered the question without attestation';
  end if;

  perform public.banca_dna_atestar_confirmacao_multipagina(
    v_conf, true, 'Completude conferida na fixture 4.2'
  );
  if not public.banca_dna_cobertura_completa(v_inv) then
    raise exception 'Valid multipage attestation did not restore coverage';
  end if;
  if (select count(*) from public.banca_dna_confirmacao_atestacoes
      where confirmacao_id = v_conf and multipagina_completa) <> 1 then
    raise exception 'Attestation was not recorded exactly once';
  end if;
end;
$test$;

select 'TESTE_4_2_OK_ANTES_DO_ROLLBACK';
rollback;
