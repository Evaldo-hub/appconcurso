-- A05: inventory registration rejects inconsistent number sets and preserves exact coverage scope.
-- Storage rows below are synthetic metadata fixtures; no file or Storage service is used.
-- Requires the synthetic harness and all DNA migrations through Block 1A.
begin;

insert into auth.users (id) values ('15000000-0000-4000-8000-000000000001');
insert into public.administradores (usuario_id)
values ('15000000-0000-4000-8000-000000000001');
insert into public.banca_provas_historicas (id, banca, prova_arquivo_path)
values ('25000000-0000-4000-8000-000000000001', 'Fixture A05', 'fixture-a05.pdf');
insert into storage.objects (bucket_id, name)
values ('banca-dna-historicos', '25000000-0000-4000-8000-000000000001/versions/35000000-0000-4000-8000-000000000001/prova.pdf');

set local role authenticated;
select set_config('request.jwt.claim.sub', '15000000-0000-4000-8000-000000000001', true);
do $test$
declare
  v_document uuid := '35000000-0000-4000-8000-000000000001';
  v_proof uuid := '25000000-0000-4000-8000-000000000001';
  v_hash text := repeat('a', 64);
  v_inventory uuid;
  v_covered integer;
  v_uncovered integer;
begin
  perform public.banca_dna_registrar_versao_documento(
    v_document, v_proof, 'prova', 'prova.pdf',
    v_proof::text || '/versions/' || v_document::text || '/prova.pdf',
    v_hash, 100
  );

  begin
    perform public.banca_dna_registrar_inventario(
      v_document, repeat('b', 64), 'Inventário inválido', 'https://example.test/a05.pdf',
      20, 3, array[1, 2, 3], 1, 'Evidência sintética', 'a05-v1', '[]'::jsonb
    );
    raise exception 'Inventory accepted a hash that differs from its document';
  exception when invalid_parameter_value then
    null;
  end;

  begin
    perform public.banca_dna_registrar_inventario(
      v_document, v_hash, 'Inventário incompleto', 'https://example.test/a05.pdf',
      20, 3, array[1, 3], 1, 'Evidência sintética', 'a05-v1', '[]'::jsonb
    );
    raise exception 'Inventory accepted a declared count that differs from its question set';
  exception when invalid_parameter_value then
    null;
  end;

  begin
    perform public.banca_dna_registrar_inventario(
      v_document, v_hash, 'Inventário duplicado', 'https://example.test/a05.pdf',
      20, 3, array[1, 2, 2], 1, 'Evidência sintética', 'a05-v1', '[]'::jsonb
    );
    raise exception 'Inventory accepted duplicate question numbers';
  exception when invalid_parameter_value then
    null;
  end;

  v_inventory := public.banca_dna_registrar_inventario(
    v_document, v_hash, 'Inventário válido', 'https://example.test/a05.pdf',
    20, 3, array[1, 2, 3], 1, 'Evidência sintética', 'a05-v1', '[]'::jsonb
  );

  select count(*) filter (where estado = 'coberta'),
         count(*) filter (where estado = 'sem_cobertura')
    into v_covered, v_uncovered
  from public.banca_dna_cobertura_inventario(v_inventory);
  if v_covered <> 0 or v_uncovered <> 3
      or public.banca_dna_cobertura_completa(v_inventory) then
    raise exception 'Unconfirmed inventory questions were treated as covered';
  end if;
end;
$test$;

rollback;
