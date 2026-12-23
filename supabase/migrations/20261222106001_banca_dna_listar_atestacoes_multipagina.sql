create function public.banca_dna_listar_atestacoes_multipagina(p_provas uuid[])
returns table (
  confirmacao_id uuid,
  prova_id uuid,
  inventario_id uuid,
  documento_sha256 text,
  modalidade text,
  pagina_inicial integer,
  pagina_final integer,
  formato text,
  versao_regra text,
  numeros integer[],
  evidencias jsonb
)
language plpgsql
stable
security definer
set search_path = pg_catalog, pg_temp
as $$
declare
  v_admin uuid := auth.uid();
begin
  if v_admin is null or not exists (
    select 1 from public.administradores a where a.usuario_id = v_admin
  ) then
    raise exception 'Acesso administrativo necessario' using errcode = '42501';
  end if;
  if p_provas is null
      or cardinality(p_provas) not between 1 and 50
      or array_position(p_provas, null) is not null
      or cardinality(p_provas) <> (
        select count(distinct ids.prova_id) from unnest(p_provas) as ids(prova_id)
      ) then
    raise exception 'Lista de provas invalida' using errcode = '22023';
  end if;

  return query
  select c.id,
         i.prova_id,
         c.inventario_id,
         c.documento_sha256,
         c.modalidade,
         c.pagina_inicial,
         c.pagina_final,
         c.formato,
         c.versao_regra,
         array_agg(distinct ci.numero order by ci.numero),
         jsonb_agg(jsonb_build_object(
           'numero', e.numero,
           'parte', e.parte,
           'fragmento', e.fragmento,
           'pagina_pdf', e.pagina_pdf,
           'pagina_impressa', e.pagina_impressa,
           'trecho', e.trecho
         ) order by e.numero, e.parte, e.fragmento)
  from public.banca_dna_confirmacoes_formato c
  join public.banca_dna_inventarios i on i.id = c.inventario_id
  join public.banca_dna_confirmacao_itens ci on ci.confirmacao_id = c.id
  join public.banca_dna_confirmacao_evidencias e
    on e.confirmacao_id = ci.confirmacao_id
   and e.inventario_id = ci.inventario_id
   and e.numero = ci.numero
  where i.prova_id = any (p_provas)
    and c.estado = 'active'
    and (c.pagina_inicial <> c.pagina_final or exists (
      select 1
      from public.banca_dna_confirmacao_evidencias ep
      where ep.confirmacao_id = c.id
      group by ep.confirmacao_id
      having count(distinct ep.pagina_pdf) > 1
    ))
    and not exists (
      select 1 from public.banca_dna_confirmacao_atestacoes a
      where a.confirmacao_id = c.id
    )
  group by c.id, i.prova_id
  order by c.confirmado_em, c.id;
end;
$$;

revoke all on function public.banca_dna_listar_atestacoes_multipagina(uuid[])
  from public, anon, authenticated, service_role;
grant execute on function public.banca_dna_listar_atestacoes_multipagina(uuid[])
  to authenticated;

notify pgrst, 'reload schema';
