create function public.banca_dna_listar_conflitos_revisao(
  p_conflito uuid default null, p_limite integer default 50, p_offset integer default 0
)
returns table (
  conflito_id uuid,
  prova_id uuid,
  inventario_id uuid,
  numero integer,
  tipo text,
  descricao text,
  estado text,
  criado_em timestamptz,
  token_revisao uuid,
  resolucao_historica jsonb,
  revisoes jsonb,
  questoes jsonb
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

  if p_conflito is not null and not exists (
    select 1 from public.banca_dna_conflitos_documentais x where x.id = p_conflito
  ) then
    raise exception 'Conflito nao encontrado' using errcode = 'P0002';
  end if;
  if p_limite is null or p_offset is null
      or p_limite not between 1 and 50 or p_offset not between 0 and 1000000 then
    raise exception 'Paginacao invalida' using errcode = '22023';
  end if;

  return query
  select x.id,
         i.prova_id,
         x.inventario_id,
         x.numero,
         x.tipo,
         x.descricao,
         x.estado,
         x.criado_em,
         coalesce(
           (select r.id from public.banca_dna_conflito_revisoes r
            where r.conflito_id = x.id order by r.versao desc limit 1),
           h.id
         ),
         case when p_conflito is null or h.id is null then null else jsonb_build_object(
           'id', h.id, 'decisao', h.decisao, 'justificativa', h.justificativa,
           'evidencia', h.evidencia, 'resolvido_por', h.resolvido_por,
           'resolvido_em', h.resolvido_em
         ) end,
         case when p_conflito is null then '[]'::jsonb else coalesce((
           select jsonb_agg(jsonb_build_object(
             'id', r.id, 'versao', r.versao, 'anterior_id', r.anterior_id,
             'resolucao_anterior_id', r.resolucao_anterior_id,
             'decidido_por', r.decidido_por, 'criado_em', r.criado_em,
             'justificativa', r.justificativa, 'evidencia', r.evidencia,
             'questoes', coalesce((
               select jsonb_agg(jsonb_build_object(
                 'numero', ri.numero, 'aceitas', ri.aceitas, 'rejeitadas', ri.rejeitadas
               ) order by ri.numero)
               from public.banca_dna_conflito_revisao_itens ri
               where ri.revisao_id = r.id
             ), '[]'::jsonb)
           ) order by r.versao)
           from public.banca_dna_conflito_revisoes r
           where r.conflito_id = x.id
         ), '[]'::jsonb) end,
         case when p_conflito is null then '[]'::jsonb else coalesce((
           select jsonb_agg(jsonb_build_object(
             'numero', ii.numero,
             'confirmacoes', coalesce((
               select jsonb_agg(jsonb_build_object(
                 'id', c.id,
                 'modalidade', c.modalidade,
                 'pagina_inicial', c.pagina_inicial,
                 'pagina_final', c.pagina_final,
                 'formato', c.formato,
                 'versao_regra', c.versao_regra,
                 'documento_sha256', c.documento_sha256,
                 'multipagina_atestada', exists (
                   select 1 from public.banca_dna_confirmacao_atestacoes a
                   where a.confirmacao_id = c.id and a.multipagina_completa
                 ),
                 'evidencias', coalesce((
                   select jsonb_agg(jsonb_build_object(
                     'parte', e.parte, 'fragmento', e.fragmento,
                     'pagina_pdf', e.pagina_pdf, 'pagina_impressa', e.pagina_impressa,
                     'trecho', e.trecho
                   ) order by e.parte, e.fragmento)
                   from public.banca_dna_confirmacao_evidencias e
                   where e.confirmacao_id = c.id and e.numero = ii.numero
                 ), '[]'::jsonb)
               ) order by c.id)
               from public.banca_dna_confirmacao_itens ci
               join public.banca_dna_confirmacoes_formato c on c.id = ci.confirmacao_id
               where ci.inventario_id = ii.inventario_id
                 and ci.numero = ii.numero
                 and c.estado = 'active'
             ), '[]'::jsonb),
             'integridade', (
               select jsonb_build_object(
                 'aceitas', d.confirmacao_ids_aceitas,
                 'rejeitadas', d.confirmacao_ids_rejeitadas
               )
               from public.banca_dna_conflito_decisoes_integridade d
               where d.conflito_id = x.id and d.inventario_id = ii.inventario_id
                 and d.numero = ii.numero
             ),
             'ultima_revisao', (
               select jsonb_build_object('aceitas', ri.aceitas, 'rejeitadas', ri.rejeitadas)
               from public.banca_dna_conflito_revisao_itens ri
               join public.banca_dna_conflito_revisoes r on r.id = ri.revisao_id
               where r.conflito_id = x.id and ri.inventario_id = ii.inventario_id
                 and ri.numero = ii.numero
               order by r.versao desc
               limit 1
             )
           ) order by ii.numero)
           from public.banca_dna_inventario_itens ii
           where ii.inventario_id = x.inventario_id
             and (x.numero is null or ii.numero = x.numero)
         ), '[]'::jsonb) end
  from public.banca_dna_conflitos_documentais x
  join public.banca_dna_inventarios i on i.id = x.inventario_id
  left join public.banca_dna_resolucoes_conflito h on h.conflito_id = x.id
  where p_conflito is null or x.id = p_conflito
  order by x.criado_em, x.id
  limit p_limite
  offset case when p_conflito is null then p_offset else 0 end;
end;
$$;

revoke all on function public.banca_dna_listar_conflitos_revisao(uuid, integer, integer)
  from public, anon, authenticated, service_role;
grant execute on function public.banca_dna_listar_conflitos_revisao(uuid, integer, integer)
  to authenticated;

notify pgrst, 'reload schema';
