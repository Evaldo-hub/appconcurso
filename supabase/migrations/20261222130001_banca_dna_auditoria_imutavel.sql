-- SEC-01: integridade da auditoria do DNA das Bancas.
-- Incremental: nao altera migrations ja aplicadas.
--
-- Causa: o default privilege de public (criado pelo ambiente Supabase para
-- postgres) concede UPDATE, DELETE e TRUNCATE a service_role em tabelas novas,
-- sobrescrevendo o grant restrito das migrations originais.
-- Correcao: revogar privilegios destrutivos e impor imutabilidade por gatilho,
-- que vale mesmo para o owner das tabelas (postgres).
-- Escritas legitimas continuam pelas funcoes SECURITY DEFINER (INSERT).

create or replace function public.banca_dna_auditoria_bloquear_alteracao()
returns trigger
language plpgsql
set search_path = pg_catalog, pg_temp
as $$
begin
  raise exception 'Registro de auditoria do DNA das Bancas e imutavel (% em %)', tg_op, tg_table_name
    using errcode = '23514';
end;
$$;

revoke all on function public.banca_dna_auditoria_bloquear_alteracao()
  from public, anon, authenticated, service_role;

-- Auditoria de perfis
revoke update, delete, truncate, references, trigger, maintain
  on public.banca_perfil_auditoria from public, anon, authenticated, service_role;
grant select, insert on public.banca_perfil_auditoria to service_role;

create trigger banca_perfil_auditoria_imutavel
  before update or delete on public.banca_perfil_auditoria
  for each row execute function public.banca_dna_auditoria_bloquear_alteracao();
create trigger banca_perfil_auditoria_sem_truncate
  before truncate on public.banca_perfil_auditoria
  for each statement execute function public.banca_dna_auditoria_bloquear_alteracao();

-- Auditoria de tarefas da fila
revoke update, delete, truncate, references, trigger, maintain
  on public.banca_dna_tarefa_auditoria from public, anon, authenticated, service_role;
grant select on public.banca_dna_tarefa_auditoria to service_role;

create trigger banca_dna_tarefa_auditoria_imutavel
  before update or delete on public.banca_dna_tarefa_auditoria
  for each row execute function public.banca_dna_auditoria_bloquear_alteracao();
create trigger banca_dna_tarefa_auditoria_sem_truncate
  before truncate on public.banca_dna_tarefa_auditoria
  for each statement execute function public.banca_dna_auditoria_bloquear_alteracao();

-- Auditoria documental
revoke update, delete, truncate, references, trigger, maintain
  on public.banca_dna_documental_auditoria from public, anon, authenticated, service_role;
grant select on public.banca_dna_documental_auditoria to service_role;

create trigger banca_dna_documental_auditoria_imutavel
  before update or delete on public.banca_dna_documental_auditoria
  for each row execute function public.banca_dna_auditoria_bloquear_alteracao();
create trigger banca_dna_documental_auditoria_sem_truncate
  before truncate on public.banca_dna_documental_auditoria
  for each statement execute function public.banca_dna_auditoria_bloquear_alteracao();

-- Registro de manifesto: ja possui imutabilidade por linha; falta TRUNCATE e grants.
revoke update, delete, truncate, references, trigger, maintain
  on public.banca_dna_manifestos_decisoes from public, anon, authenticated, service_role;

create trigger banca_dna_manifesto_sem_truncate
  before truncate on public.banca_dna_manifestos_decisoes
  for each statement execute function public.banca_dna_auditoria_bloquear_alteracao();

notify pgrst, 'reload schema';
