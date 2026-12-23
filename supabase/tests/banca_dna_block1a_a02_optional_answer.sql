-- A02: import preparation/completion is idempotent when the answer PDF is absent.
-- Storage rows below are synthetic metadata fixtures; no file or Storage service is used.
-- Requires the synthetic harness and all DNA migrations through Block 1A.
begin;

insert into auth.users (id) values ('11000000-0000-4000-8000-000000000001');
insert into public.administradores (usuario_id)
values ('11000000-0000-4000-8000-000000000001');
insert into storage.objects (bucket_id, name)
values ('banca-dna-historicos', '31000000-0000-4000-8000-000000000001/prova.pdf');

set local role authenticated;
select set_config('request.jwt.claim.sub', '11000000-0000-4000-8000-000000000001', true);
do $test$
declare
  v_import uuid := '31000000-0000-4000-8000-000000000001';
  v_prova uuid;
  v_again uuid;
  v_data jsonb := jsonb_build_object(
    'banca', 'Fixture A02',
    'instituicao', 'Órgão sintético',
    'concurso', 'Concurso sintético',
    'ano', 2025,
    'cargo', 'Cargo sintético',
    'disciplina', 'Direito',
    'prova', jsonb_build_object('nome', 'prova.pdf', 'sha256', repeat('a', 64), 'tamanho', 100),
    'gabarito', null
  );
begin
  perform public.banca_dna_preparar_importacao(v_import, v_data);
  perform public.banca_dna_preparar_importacao(v_import, v_data);
  v_prova := public.banca_dna_concluir_importacao(v_import);
  v_again := public.banca_dna_concluir_importacao(v_import);

  if v_prova is null or v_again <> v_prova then
    raise exception 'Optional-answer import did not complete idempotently';
  end if;
end;
$test$;

reset role;
do $test$
declare v_prova uuid;
begin
  select prova_id into v_prova from public.banca_dna_importacoes
  where id = '31000000-0000-4000-8000-000000000001'
    and administrador_id = '11000000-0000-4000-8000-000000000001'
    and concluido_em is not null;

  if v_prova is null
      or not exists (
        select 1 from public.banca_provas_historicas
        where id = v_prova and gabarito_arquivo_path is null
      )
      or (select count(*) from public.banca_dna_documentos where prova_id = v_prova) <> 1
      or not exists (
        select 1 from public.banca_dna_documentos
        where prova_id = v_prova and tipo = 'prova' and sha256 = repeat('a', 64)
      ) then
    raise exception 'Import without an answer PDF produced inconsistent proof/document records';
  end if;
end;
$test$;

rollback;
