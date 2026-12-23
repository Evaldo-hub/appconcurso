-- Correct the post-hardening import RPC: create the queue task and document
-- snapshot in the same transaction as the historical exam and import record.
alter table public.banca_dna_documental_auditoria
  drop constraint banca_dna_documental_auditoria_evento_check,
  add constraint banca_dna_documental_auditoria_evento_check
    check (evento in (
      'inventario_criado', 'inventario_substituido', 'confirmacao_criada',
      'confirmacao_revogada', 'revisao_exigida', 'documento_versao_criada',
      'documento_versao_ativada', 'documento_versao_revogada',
      'conflito_registrado', 'conflito_resolvido'
    ));

create or replace function public.banca_dna_concluir_importacao(p_id uuid)
returns uuid
language plpgsql
security definer
set search_path = pg_catalog, pg_temp
as $$
declare
  v_admin uuid := public.banca_dna_exigir_admin();
  v_import public.banca_dna_importacoes%rowtype;
  v_prova uuid;
  v_tarefa uuid;
  v_tipo text;
  v_doc jsonb;
  v_caminho text;
begin
  select * into v_import
  from public.banca_dna_importacoes
  where id = p_id
  for update;

  if not found or v_import.administrador_id <> v_admin then
    raise exception 'Importacao nao encontrada' using errcode = 'P0002';
  end if;

  if v_import.prova_id is not null then
    return v_import.prova_id;
  end if;

  if not exists (
    select 1 from storage.objects o
    where o.bucket_id = 'banca-dna-historicos'
      and o.name = p_id::text || '/prova.pdf'
  ) then
    raise exception 'Arquivo da prova indisponivel' using errcode = 'P0002';
  end if;

  if jsonb_typeof(v_import.dados->'gabarito') = 'object'
      and not exists (
        select 1 from storage.objects o
        where o.bucket_id = 'banca-dna-historicos'
          and o.name = p_id::text || '/gabarito.pdf'
      ) then
    raise exception 'Arquivo do gabarito indisponivel' using errcode = 'P0002';
  end if;

  insert into public.banca_provas_historicas
    (banca, orgao, concurso_nome, ano, cargo, disciplina,
     prova_arquivo_path, gabarito_arquivo_path, criado_por)
  values (
    v_import.dados->>'banca',
    v_import.dados->>'instituicao',
    v_import.dados->>'concurso',
    (v_import.dados->>'ano')::integer,
    v_import.dados->>'cargo',
    v_import.dados->>'disciplina',
    p_id::text || '/prova.pdf',
    case when jsonb_typeof(v_import.dados->'gabarito') = 'object'
      then p_id::text || '/gabarito.pdf' end,
    v_admin
  )
  returning id into v_prova;

  foreach v_tipo in array array['prova', 'gabarito'] loop
    v_doc := v_import.dados->v_tipo;
    if jsonb_typeof(v_doc) = 'object' then
      v_caminho := p_id::text || '/' || v_tipo || '.pdf';
      insert into public.banca_dna_documentos
        (prova_id, tipo, nome_original, caminho_privado, sha256, tamanho_bytes, enviado_por)
      values (
        v_prova, v_tipo, v_doc->>'nome', v_caminho, v_doc->>'sha256',
        (v_doc->>'tamanho')::integer, v_admin
      );
    end if;
  end loop;

  v_tarefa := public.banca_dna_enfileirar(v_admin, v_prova, 'extrair_prova');
  if v_tarefa is null or not exists (
    select 1
    from public.banca_dna_tarefa_documentos s
    where s.tarefa_id = v_tarefa
      and s.prova_id = v_prova
      and s.tipo = 'prova'
  ) then
    raise exception 'Snapshot documental da importacao indisponivel'
      using errcode = '55000';
  end if;

  update public.banca_dna_importacoes
  set prova_id = v_prova,
      tarefa_id = v_tarefa,
      concluido_em = clock_timestamp()
  where id = p_id;

  return v_prova;
end;
$$;

-- Revocation remains an administrator-session operation, not a service-role API.
revoke all on function public.banca_dna_revogar_documento(uuid, text)
  from public, anon, authenticated, service_role;
grant execute on function public.banca_dna_revogar_documento(uuid, text)
  to authenticated;

notify pgrst, 'reload schema';
