-- Preserve legacy candidate links without presenting them as verified provenance.
alter table public.banca_dna_questoes_proveniencia
  add column questao_candidata_id uuid
    references public.banca_questoes_historicas(id) on delete restrict;

update public.banca_dna_questoes_proveniencia
set questao_candidata_id = questao_id, questao_id = null
where classificacao = 'legado_nao_verificado' and questao_id is not null;

create function public.banca_dna_listar_auditoria_documental(
  p_prova uuid, p_documento uuid default null
)
returns table(
  id bigint, evento text, confirmacao_id uuid, documento_id uuid, administrador_id uuid,
  justificativa text, detalhes jsonb, criado_em timestamptz
)
language plpgsql
stable
security definer
set search_path = pg_catalog, pg_temp
as $$
begin
  perform public.banca_dna_exigir_admin();
  if p_prova is null then
    raise exception 'Prova obrigatoria' using errcode = '22023';
  end if;
  if p_documento is not null and not exists (
    select 1 from public.banca_dna_documentos d
    where d.id = p_documento and d.prova_id = p_prova
  ) then
    raise exception 'Documento nao pertence a prova' using errcode = '22023';
  end if;
  return query
  select a.id, a.evento, a.confirmacao_id, a.documento_id, a.administrador_id,
    a.justificativa, a.detalhes, a.criado_em
  from public.banca_dna_documental_auditoria a
  left join public.banca_dna_inventarios i on i.id = a.inventario_id
  left join public.banca_dna_documentos d on d.id = a.documento_id
  where coalesce(d.prova_id, i.prova_id) = p_prova
    and (p_documento is null or coalesce(a.documento_id, i.documento_id) = p_documento)
  order by a.criado_em, a.id;
end;
$$;

revoke all on function public.banca_dna_listar_auditoria_documental(uuid, uuid)
  from public, anon, authenticated, service_role;
grant execute on function public.banca_dna_listar_auditoria_documental(uuid, uuid)
  to authenticated;

notify pgrst, 'reload schema';
