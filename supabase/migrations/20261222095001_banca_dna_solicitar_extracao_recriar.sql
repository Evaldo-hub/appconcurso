-- The documental_v2 migration already creates this exact one-argument
-- signature; block1a_hardening creates it again after changing its contract.
-- Remove only that signature immediately before hardening. RESTRICT is
-- intentional: unexpected catalog dependencies must stop the migration.
do $preflight$
declare
  v_function oid := to_regprocedure('public.banca_dna_solicitar_extracao(uuid)');
begin
  if v_function is null then
    raise exception 'Expected banca_dna_solicitar_extracao(uuid) before Block 1A hardening';
  end if;

  if exists (
    select 1
    from pg_depend d
    where d.refclassid = 'pg_proc'::regclass
      and d.refobjid = v_function
      and d.deptype in ('n', 'a', 'i', 'e')
  ) then
    raise exception 'Unexpected catalog dependency on banca_dna_solicitar_extracao(uuid); inspect before hardening';
  end if;
end;
$preflight$;

drop function public.banca_dna_solicitar_extracao(uuid) restrict;
