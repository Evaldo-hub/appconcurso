-- A03: queued extraction keeps its immutable document snapshot across activation of a newer version.
-- Storage rows below are synthetic metadata fixtures; no file or Storage service is used.
-- Requires the synthetic harness and all DNA migrations through Block 1A.
begin;

insert into auth.users (id) values ('12000000-0000-4000-8000-000000000001');
insert into public.administradores (usuario_id)
values ('12000000-0000-4000-8000-000000000001');
insert into public.banca_provas_historicas (id, banca, prova_arquivo_path)
values ('22000000-0000-4000-8000-000000000001', 'Fixture A03', 'fixture-a03.pdf');
insert into storage.objects (bucket_id, name) values
  ('banca-dna-historicos', '22000000-0000-4000-8000-000000000001/versions/32000000-0000-4000-8000-000000000001/prova.pdf'),
  ('banca-dna-historicos', '22000000-0000-4000-8000-000000000001/versions/32000000-0000-4000-8000-000000000002/prova.pdf');

set local role authenticated;
select set_config('request.jwt.claim.sub', '12000000-0000-4000-8000-000000000001', true);
do $test$
declare
  v_task uuid;
  v_again uuid;
begin
  if public.banca_dna_registrar_versao_documento(
      '32000000-0000-4000-8000-000000000001',
      '22000000-0000-4000-8000-000000000001',
      'prova', 'prova-v1.pdf',
      '22000000-0000-4000-8000-000000000001/versions/32000000-0000-4000-8000-000000000001/prova.pdf',
      repeat('a', 64), 100
    ) <> 1 then
    raise exception 'Initial document version is not version 1';
  end if;

  v_task := public.banca_dna_solicitar_extracao('22000000-0000-4000-8000-000000000001');
  if v_task is null then raise exception 'Extraction request did not create a task'; end if;

  if public.banca_dna_registrar_versao_documento(
      '32000000-0000-4000-8000-000000000002',
      '22000000-0000-4000-8000-000000000001',
      'prova', 'prova-v2.pdf',
      '22000000-0000-4000-8000-000000000001/versions/32000000-0000-4000-8000-000000000002/prova.pdf',
      repeat('b', 64), 120
    ) <> 2 then
    raise exception 'Second document version is not version 2';
  end if;
  perform public.banca_dna_ativar_versao_documento(
    '32000000-0000-4000-8000-000000000002'
  );

  v_again := public.banca_dna_solicitar_extracao('22000000-0000-4000-8000-000000000001');
  if v_again <> v_task then raise exception 'Repeated request created a second active task'; end if;
end;
$test$;

reset role;
do $test$
begin
  if not exists (
    select 1
    from public.banca_dna_tarefas t
    join public.banca_dna_tarefa_documentos s on s.tarefa_id = t.id
    where t.prova_id = '22000000-0000-4000-8000-000000000001'
      and t.status = 'pending'
      and s.tipo = 'prova'
      and s.documento_id = '32000000-0000-4000-8000-000000000001'
      and s.documento_versao = 1
      and s.documento_sha256 = repeat('a', 64)
      and s.caminho_privado = '22000000-0000-4000-8000-000000000001/versions/32000000-0000-4000-8000-000000000001/prova.pdf'
      and s.tamanho_bytes = 100
  )
      or not exists (
        select 1 from public.banca_dna_documentos
        where id = '32000000-0000-4000-8000-000000000002'
          and versao = 2 and corrente
      )
      or (select count(*) from public.banca_dna_tarefas
        where prova_id = '22000000-0000-4000-8000-000000000001'
          and operacao = 'extrair_prova' and status in ('pending', 'processing')) <> 1
      or (select count(*) from public.banca_dna_tarefa_documentos
        where prova_id = '22000000-0000-4000-8000-000000000001'
          and tipo = 'prova') <> 1 then
    raise exception 'Document activation changed or duplicated the task document snapshot';
  end if;
end;
$test$;

rollback;
