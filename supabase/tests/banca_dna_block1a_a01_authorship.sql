-- A01: authenticated administrative RPCs derive authorship from auth.uid().
-- Requires the synthetic harness and all DNA migrations through Block 1A.
begin;

insert into auth.users (id) values
  ('10000000-0000-4000-8000-000000000001'),
  ('10000000-0000-4000-8000-000000000002');
insert into public.administradores (usuario_id)
values ('10000000-0000-4000-8000-000000000001');
insert into public.banca_provas_historicas (id, banca, prova_arquivo_path)
values ('20000000-0000-4000-8000-000000000001', 'Fixture A01', 'fixture-a01.pdf');
insert into storage.objects (bucket_id, name) values
  ('banca-dna-historicos', '20000000-0000-4000-8000-000000000001/versions/30000000-0000-4000-8000-000000000001/prova.pdf'),
  ('banca-dna-historicos', '20000000-0000-4000-8000-000000000001/versions/30000000-0000-4000-8000-000000000002/prova.pdf');

set local role authenticated;
select set_config('request.jwt.claim.sub', '', true);
do $test$
begin
  begin
    perform public.banca_dna_registrar_versao_documento(
      '30000000-0000-4000-8000-000000000002',
      '20000000-0000-4000-8000-000000000001',
      'prova', 'nao-autorizada.pdf',
      '20000000-0000-4000-8000-000000000001/versions/30000000-0000-4000-8000-000000000002/prova.pdf',
      repeat('b', 64), 100
    );
    raise exception 'RPC accepted a request without an authenticated user';
  exception when insufficient_privilege then
    null;
  end;
end;
$test$;

select set_config('request.jwt.claim.sub', '10000000-0000-4000-8000-000000000002', true);
do $test$
begin
  begin
    perform public.banca_dna_registrar_versao_documento(
      '30000000-0000-4000-8000-000000000002',
      '20000000-0000-4000-8000-000000000001',
      'prova', 'nao-administrativa.pdf',
      '20000000-0000-4000-8000-000000000001/versions/30000000-0000-4000-8000-000000000002/prova.pdf',
      repeat('b', 64), 100
    );
    raise exception 'RPC accepted a non-administrator';
  exception when insufficient_privilege then
    null;
  end;
end;
$test$;

select set_config('request.jwt.claim.sub', '10000000-0000-4000-8000-000000000001', true);
do $test$
declare v_version integer;
begin
  v_version := public.banca_dna_registrar_versao_documento(
    '30000000-0000-4000-8000-000000000001',
    '20000000-0000-4000-8000-000000000001',
    'prova', 'prova.pdf',
    '20000000-0000-4000-8000-000000000001/versions/30000000-0000-4000-8000-000000000001/prova.pdf',
    repeat('a', 64), 100
  );
  if v_version <> 1 then raise exception 'Unexpected first document version: %', v_version; end if;
end;
$test$;

reset role;
do $test$
begin
  if (select count(*) from public.banca_dna_documentos) <> 1
      or not exists (
        select 1 from public.banca_dna_documentos
        where id = '30000000-0000-4000-8000-000000000001'
          and enviado_por = '10000000-0000-4000-8000-000000000001'
      )
      or not exists (
        select 1 from public.banca_dna_documental_auditoria
        where documento_id = '30000000-0000-4000-8000-000000000001'
          and administrador_id = '10000000-0000-4000-8000-000000000001'
          and evento = 'documento_versao_criada'
      ) then
    raise exception 'Document metadata or audit actor does not match the authenticated administrator';
  end if;
end;
$test$;

rollback;
