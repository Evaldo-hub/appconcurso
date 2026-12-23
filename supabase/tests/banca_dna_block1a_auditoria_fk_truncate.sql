-- SEC-01 (correcao 20261222140001): FKs de auditoria em RESTRICT e bloqueio de TRUNCATE.
-- Comportamento real, sem desabilitar gatilhos. Dados sinteticos identificados
-- pelo marcador TESTE-COD05-AUD-FK. Toda a execucao termina em rollback.
-- Casos: 1 exclusao de usuario com auditoria e recusada pela FK (linha de auditoria intacta);
-- 2 exclusao de perfil com auditoria e recusada pela FK (linha de auditoria intacta);
-- 3 exclusao de perfil sem auditoria continua permitida;
-- 4 TRUNCATE em cada tabela protegida e recusado, com contagem preservada.
do $guard$
begin
  if current_setting('app.dna_ambiente', true) is distinct from 'homologacao-iezoljmignjvnpbmlgzc' then
    raise exception 'Destino nao autorizado para o teste de auditoria FK/TRUNCATE';
  end if;
end;
$guard$;

begin;

do $t$
declare
  c_user constant uuid := '99000000-0000-4000-8000-0000000000f1';
  c_marca constant text := 'TESTE-COD05-AUD-FK';
  v_perf uuid;
  v_perf_livre uuid;
  v_ok boolean;
  v_n integer;
  v_tabela text;
  v_tabelas text[] := array[
    'banca_dna_documento_revogacoes', 'banca_dna_conflito_revisoes',
    'banca_dna_conflito_revisao_itens', 'banca_dna_conflito_decisoes_integridade',
    'banca_dna_confirmacao_atestacoes', 'banca_dna_tarefa_documentos',
    'banca_dna_questoes_proveniencia', 'banca_dna_extracoes_concluidas',
    'banca_dna_lotes_extracao', 'banca_questoes_historicas'];
  v_antes bigint;
  v_depois bigint;
  v_sqlstate text;
begin
  if exists (select 1 from auth.users where id = c_user) then
    raise exception 'Fixture sintetica de auditoria FK ja existe; abortando sem alterar dados';
  end if;

  insert into auth.users (id) values (c_user);
  insert into public.banca_perfis (banca, perfil) values (c_marca, '{}') returning id into v_perf;
  insert into public.banca_perfil_auditoria (perfil_id, status_novo, administrador_id, justificativa)
    values (v_perf, 'pending_review', c_user, c_marca);

  -- Caso 1: usuario com auditoria nao pode ser excluido; a linha de auditoria permanece.
  v_ok := false;
  begin
    delete from auth.users where id = c_user;
  exception when foreign_key_violation then
    v_ok := true;
  end;
  if not v_ok then
    raise exception 'CASO 1 FALHOU: exclusao de usuario com auditoria nao foi recusada pela FK';
  end if;
  select count(*) into v_n from public.banca_perfil_auditoria
    where perfil_id = v_perf and administrador_id = c_user and justificativa = c_marca;
  if v_n <> 1 then
    raise exception 'CASO 1 FALHOU: linha de auditoria alterada apos tentativa de exclusao (% linhas)', v_n;
  end if;
  raise notice 'CASO 1 OK: exclusao de usuario com auditoria recusada, auditoria intacta';

  -- Caso 2: perfil com auditoria nao pode ser excluido; a auditoria permanece vinculada.
  v_ok := false;
  begin
    delete from public.banca_perfis where id = v_perf;
  exception when foreign_key_violation then
    v_ok := true;
  end;
  if not v_ok then
    raise exception 'CASO 2 FALHOU: exclusao de perfil com auditoria nao foi recusada pela FK';
  end if;
  select count(*) into v_n from public.banca_perfil_auditoria where perfil_id = v_perf;
  if v_n <> 1 then
    raise exception 'CASO 2 FALHOU: auditoria do perfil alterada (% linhas)', v_n;
  end if;
  raise notice 'CASO 2 OK: exclusao de perfil com auditoria recusada, auditoria intacta';

  -- Caso 3: perfil sem auditoria continua excluivel (comportamento preservado).
  insert into public.banca_perfis (banca, perfil) values (c_marca || '-LIVRE', '{}') returning id into v_perf_livre;
  delete from public.banca_perfis where id = v_perf_livre;
  select count(*) into v_n from public.banca_perfis where id = v_perf_livre;
  if v_n <> 0 then
    raise exception 'CASO 3 FALHOU: perfil sem auditoria nao foi excluido';
  end if;
  raise notice 'CASO 3 OK: perfil sem auditoria continua excluivel';

  -- Caso 4: TRUNCATE recusado em cada tabela protegida, com contagem preservada.
  foreach v_tabela in array v_tabelas loop
    execute format('select count(*) from public.%I', v_tabela) into v_antes;
    v_ok := false;
    v_sqlstate := null;
    begin
      execute format('truncate table public.%I', v_tabela);
    exception when others then
      v_ok := true;
      v_sqlstate := sqlstate;
    end;
    if not v_ok then
      raise exception 'CASO 4 FALHOU: TRUNCATE em % nao foi recusado', v_tabela;
    end if;
    -- 23514 = bloqueio do gatilho. 0A000 = FK referenciada impede o TRUNCATE antes do gatilho.
    if v_sqlstate not in ('23514', '0A000') then
      raise exception 'CASO 4 FALHOU: TRUNCATE em % falhou com sqlstate inesperado %', v_tabela, v_sqlstate;
    end if;
    execute format('select count(*) from public.%I', v_tabela) into v_depois;
    if v_antes <> v_depois then
      raise exception 'CASO 4 FALHOU: contagem de % alterada (% -> %)', v_tabela, v_antes, v_depois;
    end if;
    raise notice 'CASO 4 OK: TRUNCATE em % recusado (sqlstate %)', v_tabela, v_sqlstate;
  end loop;
end;
$t$;

rollback;
