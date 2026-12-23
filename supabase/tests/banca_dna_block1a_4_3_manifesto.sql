-- Frente 4.3: manifesto imutavel de decisoes com hash SHA-256. Cobre geracao
-- recusada sem cobertura, idempotencia, verificacao de integridade e atualidade,
-- imutabilidade, auditoria, autorizacao e deteccao de drift apos revogacao.
-- Requer a migration 20261222110001; todas as alteracoes sao revertidas pelo rollback final.
-- Destinos aceitos: cluster local descartavel, ou projeto de homologacao
-- dna-bancas-block1a-test (iezoljmignjvnpbmlgzc), marcado pela variavel
-- app.dna_ambiente definida na mesma sessao antes deste script.
do $guard$
begin
  if current_setting('app.dna_ambiente', true) = 'homologacao-iezoljmignjvnpbmlgzc' then
    null;
  else
    raise exception 'Destino nao autorizado para o teste 4.3';
  end if;
  if exists (select 1 from auth.users where id = '99000000-0000-4000-8000-000000000001') then
    raise exception 'Fixture sintetica ja existe; abortando sem alterar dados';
  end if;
end;
$guard$;

begin;

insert into auth.users (id) values ('99000000-0000-4000-8000-000000000001');
insert into public.administradores (usuario_id)
values ('99000000-0000-4000-8000-000000000001');
insert into public.banca_provas_historicas (id, banca, prova_arquivo_path)
values ('99000000-0000-4000-8000-000000000002', 'Fixture 4.3', 'fixture.pdf');
insert into storage.objects (bucket_id, name) values
  ('banca-dna-historicos', '99000000-0000-4000-8000-000000000002/versions/99000000-0000-4000-8000-000000000003/prova.pdf');

select set_config('request.jwt.claim.sub', '99000000-0000-4000-8000-000000000001', true);
select set_config('request.jwt.claims', '{"sub":"99000000-0000-4000-8000-000000000001","role":"authenticated"}', true);

do $test$
declare
  v_prova constant uuid := '99000000-0000-4000-8000-000000000002';
  v_doc constant uuid := '99000000-0000-4000-8000-000000000003';
  v_hash constant text := repeat('d', 64);
  v_inv uuid;
  v_base jsonb;
  v_conf uuid;
  v_r1 jsonb;
  v_r2 jsonb;
  v_m1 uuid;
  v_v jsonb;
  v_count integer;
begin
  perform public.banca_dna_registrar_versao_documento(
    v_doc, v_prova, 'prova', 'prova.pdf',
    v_prova::text || '/versions/' || v_doc::text || '/prova.pdf',
    v_hash, 100
  );
  v_inv := public.banca_dna_registrar_inventario(
    v_doc, v_hash, 'Inventario 4.3', 'https://example.test/prova.pdf',
    1, 1, array[1], 1, 'Questao conferida', 'test-v1', '[]'::jsonb
  );

  select jsonb_agg(jsonb_build_object(
    'numero', 1, 'parte', p.parte, 'fragmento', 1,
    'pagina_pdf', 1, 'trecho', 'Evidencia sintetica ' || p.parte
  ) order by p.parte) into v_base
  from unnest(array['enunciado', 'alternativa_A', 'alternativa_B',
    'alternativa_C', 'alternativa_D', 'alternativa_E']::text[]) p(parte);

  -- Negativo: sem confirmacao, a cobertura esta incompleta e o manifesto nao e gerado.
  begin
    perform public.banca_dna_gerar_manifesto_decisoes(v_inv);
    raise exception 'Manifest generated without full coverage';
  exception when sqlstate '23514' then
    if sqlerrm not like 'Cobertura%' then raise; end if;
  end;

  v_conf := public.banca_dna_confirmar_formato(
    v_inv, v_hash, 'questao', array[1], 1, 1, 1,
    'Conferencia 4.3', 'multipla_escolha_ae', 'test-v1', v_base
  );
  if not public.banca_dna_cobertura_completa(v_inv) then
    raise exception 'Fixture confirmation did not cover the inventory';
  end if;

  -- Positivo: primeira geracao cria o manifesto.
  v_r1 := public.banca_dna_gerar_manifesto_decisoes(v_inv);
  if (v_r1->>'reutilizado')::boolean then
    raise exception 'First generation reported reuse';
  end if;
  v_m1 := (v_r1->>'manifesto_id')::uuid;

  -- Idempotencia: mesmo estado gera o mesmo hash e reutiliza o registro.
  v_r2 := public.banca_dna_gerar_manifesto_decisoes(v_inv);
  if (v_r2->>'manifesto_id')::uuid <> v_m1 or not (v_r2->>'reutilizado')::boolean then
    raise exception 'Repeated generation did not reuse the manifest';
  end if;
  select count(*) into v_count from public.banca_dna_manifestos_decisoes where inventario_id = v_inv;
  if v_count <> 1 then
    raise exception 'Expected 1 manifest, found %', v_count;
  end if;

  -- Integridade e atualidade do manifesto recem-gerado.
  v_v := public.banca_dna_verificar_manifesto_decisoes(v_m1);
  if not (v_v->>'integro')::boolean or not (v_v->>'atual')::boolean then
    raise exception 'Fresh manifest failed verification: %', v_v;
  end if;

  -- Imutabilidade: update e delete rejeitados.
  begin
    update public.banca_dna_manifestos_decisoes set gerado_em = gerado_em where id = v_m1;
    raise exception 'Manifest update was accepted';
  exception when sqlstate '23514' then null;
  end;
  begin
    delete from public.banca_dna_manifestos_decisoes where id = v_m1;
    raise exception 'Manifest delete was accepted';
  exception when sqlstate '23514' then null;
  end;

  -- Auditoria: exatamente um evento de geracao (a reutilizacao nao audita).
  select count(*) into v_count from public.banca_dna_documental_auditoria
  where inventario_id = v_inv and evento = 'manifesto_decisoes_gerado';
  if v_count <> 1 then
    raise exception 'Expected 1 manifest audit event, found %', v_count;
  end if;

  -- Autorizacao: usuario autenticado sem perfil administrativo.
  perform set_config('request.jwt.claim.sub', '99000000-0000-4000-8000-000000000009', true);
  perform set_config('request.jwt.claims', '{"sub":"99000000-0000-4000-8000-000000000009","role":"authenticated"}', true);
  begin
    perform public.banca_dna_gerar_manifesto_decisoes(v_inv);
    raise exception 'Non-admin generated a manifest';
  exception when sqlstate '42501' then null;
  end;
  begin
    perform public.banca_dna_verificar_manifesto_decisoes(v_m1);
    raise exception 'Non-admin verified a manifest';
  exception when sqlstate '42501' then null;
  end;
  perform set_config('request.jwt.claim.sub', '99000000-0000-4000-8000-000000000001', true);
  perform set_config('request.jwt.claims', '{"sub":"99000000-0000-4000-8000-000000000001","role":"authenticated"}', true);

  -- Drift: revogar a confirmacao mantem o hash integro, mas o manifesto deixa de ser atual.
  perform public.banca_dna_revogar_confirmacao(v_conf, 'Revogacao de teste 4.3');
  v_v := public.banca_dna_verificar_manifesto_decisoes(v_m1);
  if not (v_v->>'integro')::boolean or (v_v->>'atual')::boolean then
    raise exception 'Revocation drift not detected: %', v_v;
  end if;

  -- Sem cobertura apos a revogacao, nova geracao e recusada.
  begin
    perform public.banca_dna_gerar_manifesto_decisoes(v_inv);
    raise exception 'Manifest generated after revocation';
  exception when sqlstate '23514' then null;
  end;
end;
$test$;

select 'TESTE_4_3_OK_ANTES_DO_ROLLBACK';
rollback;
