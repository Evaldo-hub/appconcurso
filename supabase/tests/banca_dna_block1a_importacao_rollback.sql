-- Fault injection verifies that an audit failure rolls back the complete import.
-- Run only against the synthetic, disposable PostgreSQL target named by
-- app.dna_expected_user and app.dna_expected_port.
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

insert into auth.users (id) values ('11000000-0000-4000-8000-000000000022');
insert into public.administradores (usuario_id)
values ('11000000-0000-4000-8000-000000000022');
insert into storage.objects (bucket_id, name)
values ('banca-dna-historicos', '31000000-0000-4000-8000-000000000022/prova.pdf');

set local role authenticated;
select set_config('request.jwt.claim.sub', '11000000-0000-4000-8000-000000000022', true);
select public.banca_dna_preparar_importacao(
  '31000000-0000-4000-8000-000000000022',
  jsonb_build_object(
    'banca', 'Fixture rollback A02',
    'instituicao', 'Órgão sintético',
    'concurso', 'Concurso sintético',
    'ano', 2025,
    'cargo', 'Cargo sintético',
    'disciplina', 'Direito',
    'prova', jsonb_build_object('nome', 'prova.pdf', 'sha256', repeat('e', 64), 'tamanho', 100),
    'gabarito', null
  )
);
reset role;

create function pg_temp.banca_dna_falhar_auditoria_fixture()
returns trigger language plpgsql as $$
begin
  if new.administrador_id = '11000000-0000-4000-8000-000000000022'::uuid then
    raise exception 'Falha de auditoria sintetica' using errcode = 'P1234';
  end if;
  return new;
end;
$$;

create trigger banca_dna_falhar_auditoria_fixture
after insert on public.banca_dna_tarefa_auditoria
for each row execute function pg_temp.banca_dna_falhar_auditoria_fixture();

set local role authenticated;
do $test$
begin
  begin
    perform public.banca_dna_concluir_importacao('31000000-0000-4000-8000-000000000022');
    raise exception 'A importacao deveria falhar na auditoria';
  exception when sqlstate 'P1234' then
    null;
  end;
end;
$test$;
reset role;

do $test$
begin
  if not exists (
    select 1 from public.banca_dna_importacoes
    where id = '31000000-0000-4000-8000-000000000022'
      and prova_id is null and tarefa_id is null and concluido_em is null
  ) or exists (
    select 1 from public.banca_provas_historicas
    where prova_arquivo_path = '31000000-0000-4000-8000-000000000022/prova.pdf'
  ) or exists (
    select 1 from public.banca_dna_documentos
    where caminho_privado = '31000000-0000-4000-8000-000000000022/prova.pdf'
  ) or exists (
    select 1 from public.banca_dna_tarefas
    where solicitado_por = '11000000-0000-4000-8000-000000000022'
  ) or exists (
    select 1 from public.banca_dna_tarefa_auditoria
    where administrador_id = '11000000-0000-4000-8000-000000000022'
  ) then
    raise exception 'Falha de auditoria deixou registros parciais';
  end if;
end;
$test$;

drop trigger banca_dna_falhar_auditoria_fixture on public.banca_dna_tarefa_auditoria;
set local role authenticated;
select public.banca_dna_concluir_importacao('31000000-0000-4000-8000-000000000022');
reset role;

do $test$
begin
  if not exists (
    select 1
    from public.banca_dna_importacoes i
    join public.banca_dna_tarefas t on t.id = i.tarefa_id and t.prova_id = i.prova_id
    join public.banca_dna_tarefa_documentos s on s.tarefa_id = t.id and s.prova_id = i.prova_id
    join public.banca_dna_tarefa_auditoria a on a.tarefa_id = t.id
    where i.id = '31000000-0000-4000-8000-000000000022'
      and i.concluido_em is not null
      and s.tipo = 'prova'
      and a.administrador_id = '11000000-0000-4000-8000-000000000022'
  ) then
    raise exception 'Repeticao apos falha nao concluiu a importacao integralmente';
  end if;
end;
$test$;

rollback;
