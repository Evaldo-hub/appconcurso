-- SEC-01 (correcao incremental): integridade referencial e TRUNCATE do DNA das Bancas.
-- Nao altera migrations ja aplicadas.
--
-- Causa 1: FKs de tabelas de auditoria com ON DELETE SET NULL / CASCADE tentam
-- UPDATE/DELETE em linhas que a imutabilidade (SEC-01) bloqueia. O efeito era um
-- erro de trigger opaco, e nao uma regra explicita.
-- Correcao 1: ON DELETE RESTRICT. Excluir usuario ou perfil com historico de
-- auditoria passa a ser recusado pela propria FK, sem tocar nas linhas de auditoria.
--
-- Causa 2: tabelas operacionais e de proveniencia/revogacao/revisao do DNA nao
-- tinham gatilho contra TRUNCATE.
-- Correcao 2: gatilho before truncate por instrucao e REVOKE de TRUNCATE.

-- 1. FKs das tabelas de auditoria
alter table public.banca_perfil_auditoria
  drop constraint banca_perfil_auditoria_administrador_id_fkey,
  add constraint banca_perfil_auditoria_administrador_id_fkey
    foreign key (administrador_id) references auth.users (id) on delete restrict;

alter table public.banca_perfil_auditoria
  drop constraint banca_perfil_auditoria_perfil_id_fkey,
  add constraint banca_perfil_auditoria_perfil_id_fkey
    foreign key (perfil_id) references public.banca_perfis (id) on delete restrict;

alter table public.banca_dna_tarefa_auditoria
  drop constraint banca_dna_tarefa_auditoria_administrador_id_fkey,
  add constraint banca_dna_tarefa_auditoria_administrador_id_fkey
    foreign key (administrador_id) references auth.users (id) on delete restrict;

-- 2. Bloqueio de TRUNCATE
create or replace function public.banca_dna_bloquear_truncate()
returns trigger
language plpgsql
set search_path = pg_catalog, pg_temp
as $$
begin
  raise exception 'TRUNCATE bloqueado em tabela do DNA das Bancas (%)', tg_table_name
    using errcode = '23514';
end;
$$;

revoke all on function public.banca_dna_bloquear_truncate()
  from public, anon, authenticated, service_role;

revoke truncate on
  public.banca_dna_documento_revogacoes,
  public.banca_dna_conflito_revisoes,
  public.banca_dna_conflito_revisao_itens,
  public.banca_dna_conflito_decisoes_integridade,
  public.banca_dna_confirmacao_atestacoes,
  public.banca_dna_tarefa_documentos,
  public.banca_dna_questoes_proveniencia,
  public.banca_dna_extracoes_concluidas,
  public.banca_dna_lotes_extracao,
  public.banca_questoes_historicas
from public, anon, authenticated, service_role;

create trigger banca_dna_documento_revogacoes_sem_truncate
  before truncate on public.banca_dna_documento_revogacoes
  for each statement execute function public.banca_dna_bloquear_truncate();
create trigger banca_dna_conflito_revisoes_sem_truncate
  before truncate on public.banca_dna_conflito_revisoes
  for each statement execute function public.banca_dna_bloquear_truncate();
create trigger banca_dna_conflito_revisao_itens_sem_truncate
  before truncate on public.banca_dna_conflito_revisao_itens
  for each statement execute function public.banca_dna_bloquear_truncate();
create trigger banca_dna_conflito_decisoes_integridade_sem_truncate
  before truncate on public.banca_dna_conflito_decisoes_integridade
  for each statement execute function public.banca_dna_bloquear_truncate();
create trigger banca_dna_confirmacao_atestacoes_sem_truncate
  before truncate on public.banca_dna_confirmacao_atestacoes
  for each statement execute function public.banca_dna_bloquear_truncate();
create trigger banca_dna_tarefa_documentos_sem_truncate
  before truncate on public.banca_dna_tarefa_documentos
  for each statement execute function public.banca_dna_bloquear_truncate();
create trigger banca_dna_questoes_proveniencia_sem_truncate
  before truncate on public.banca_dna_questoes_proveniencia
  for each statement execute function public.banca_dna_bloquear_truncate();
create trigger banca_dna_extracoes_concluidas_sem_truncate
  before truncate on public.banca_dna_extracoes_concluidas
  for each statement execute function public.banca_dna_bloquear_truncate();
create trigger banca_dna_lotes_extracao_sem_truncate
  before truncate on public.banca_dna_lotes_extracao
  for each statement execute function public.banca_dna_bloquear_truncate();
create trigger banca_questoes_historicas_sem_truncate
  before truncate on public.banca_questoes_historicas
  for each statement execute function public.banca_dna_bloquear_truncate();

notify pgrst, 'reload schema';
