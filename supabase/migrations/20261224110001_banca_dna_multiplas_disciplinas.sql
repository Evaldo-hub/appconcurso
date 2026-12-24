-- Permite que um candidato represente uma banca com varias disciplinas e areas.
create or replace function public.banca_dna_salvar_candidato(p_perfil jsonb)
returns uuid
language plpgsql
security definer
set search_path = pg_catalog, pg_temp
as $$
declare
  v_admin constant uuid := public.banca_dna_exigir_admin();
  v_banca text := trim(p_perfil->>'banca');
  v_disciplina text := trim(p_perfil->'por_disciplina'->0->>'nome');
  v_area text := trim(p_perfil->'por_area_profissional'->0->>'nome');
  v_version integer;
  v_id uuid;
begin
  if p_perfil->>'status' is distinct from 'pending_review'
     or p_perfil->>'versao_algoritmo' is distinct from 'banca-dna-estatistico-v1'
     or nullif(v_banca, '') is null or nullif(v_disciplina, '') is null or nullif(v_area, '') is null
     or jsonb_typeof(p_perfil->'por_disciplina') is distinct from 'array'
     or jsonb_typeof(p_perfil->'por_area_profissional') is distinct from 'array'
     or jsonb_array_length(p_perfil->'por_disciplina') < 1
     or jsonb_array_length(p_perfil->'por_area_profissional') <> 1
     or jsonb_typeof(p_perfil->'proveniencia'->'registros') is distinct from 'array'
     or coalesce((p_perfil->>'quantidade_questoes')::integer, 0) < 1
     or jsonb_array_length(p_perfil->'proveniencia'->'registros') <> coalesce((p_perfil->>'quantidade_questoes')::integer, 0)
     or p_perfil->>'periodo_inicio' is null or p_perfil->>'periodo_fim' is null then
    raise exception 'Candidato invalido' using errcode = '22023';
  end if;
  perform pg_advisory_xact_lock(hashtextextended(jsonb_build_array(lower(v_banca), lower(v_disciplina), lower(v_area))::text, 0));
  select coalesce(max(versao), 0) + 1 into v_version from public.banca_perfis
    where lower(trim(banca)) = lower(v_banca)
      and coalesce(lower(trim(disciplina)), '') = lower(v_disciplina)
      and coalesce(lower(trim(area_cargo)), '') = lower(v_area);
  insert into public.banca_perfis (banca, disciplina, area_cargo, periodo_inicio, periodo_fim, versao, perfil, quantidade_questoes, status)
  values (v_banca, v_disciplina, v_area, (p_perfil->>'periodo_inicio')::integer, (p_perfil->>'periodo_fim')::integer,
    v_version, p_perfil, (p_perfil->>'quantidade_questoes')::integer, 'pending_review')
  returning id into v_id;
  insert into public.banca_perfil_auditoria (perfil_id, status_anterior, status_novo, administrador_id)
    values (v_id, null, 'pending_review', v_admin);
  return v_id;
end;
$$;
