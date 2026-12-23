-- Effective ACL checks on synthetic local roles, not a substitute for Supabase.
begin;

do $test$
declare
  v_human text;
  v_technical text;
  v_table text;
begin
  foreach v_human in array array[
    'public.banca_dna_solicitar_extracao(uuid)',
    'public.banca_dna_revogar_documento(uuid,text)',
    'public.banca_dna_atestar_confirmacao_multipagina(uuid,boolean,text)',
    'public.banca_dna_listar_auditoria_documental(uuid,uuid)'
  ] loop
    if not has_function_privilege('authenticated', v_human, 'EXECUTE')
        or has_function_privilege('anon', v_human, 'EXECUTE')
        or has_function_privilege('service_role', v_human, 'EXECUTE') then
      raise exception 'Unexpected human RPC privileges: %', v_human;
    end if;
  end loop;

  foreach v_technical in array array[
    'public.banca_dna_reservar_tarefa(text)',
    'public.banca_dna_gravar_lote_prova_v2(uuid,uuid,uuid,text,integer,integer,integer,text,jsonb)',
    'public.banca_dna_concluir_prova(uuid,uuid)'
  ] loop
    if not has_function_privilege('service_role', v_technical, 'EXECUTE')
        or has_function_privilege('anon', v_technical, 'EXECUTE')
        or has_function_privilege('authenticated', v_technical, 'EXECUTE') then
      raise exception 'Unexpected worker RPC privileges: %', v_technical;
    end if;
  end loop;

  if to_regprocedure('public.banca_dna_solicitar_extracao(uuid,uuid)') is not null
      or has_function_privilege('service_role',
        'public.banca_dna_registrar_inventario(uuid,uuid,text,text,text,integer,integer,integer[],integer,text,text,jsonb)',
        'EXECUTE') then
    raise exception 'Legacy administrative identity contract remains executable';
  end if;

  foreach v_table in array array[
    'banca_dna_tarefa_documentos', 'banca_dna_documento_revogacoes',
    'banca_dna_confirmacao_atestacoes', 'banca_dna_conflito_decisoes_integridade'
  ] loop
    if not exists (
      select 1 from pg_catalog.pg_class c
      join pg_catalog.pg_namespace n on n.oid = c.relnamespace
      where n.nspname = 'public' and c.relname = v_table and c.relrowsecurity
    ) or has_table_privilege('service_role', format('public.%I', v_table), 'INSERT,UPDATE,DELETE')
      or has_table_privilege('authenticated', format('public.%I', v_table), 'INSERT,UPDATE,DELETE') then
      raise exception 'Unexpected table security for %', v_table;
    end if;
  end loop;
end;
$test$;

rollback;
