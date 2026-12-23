-- COD-01: revogacao documental idempotente (chamadas sequenciais).
-- Requer migrations ate 20261222130002. Todas as alteracoes sao revertidas pelo rollback final.
-- Destino aceito: projeto de homologacao iezoljmignjvnpbmlgzc, marcado pela variavel app.dna_ambiente.
do $guard$
begin
  if current_setting('app.dna_ambiente', true) is distinct from 'homologacao-iezoljmignjvnpbmlgzc' then
    raise exception 'Destino nao autorizado para o teste de revogacao idempotente';
  end if;
  if exists (select 1 from auth.users where id = '95000000-0000-4000-8000-000000000001') then
    raise exception 'Fixture sintetica ja existe; abortando sem alterar dados';
  end if;
end;
$guard$;

begin;

insert into auth.users (id) values ('95000000-0000-4000-8000-000000000001');
insert into public.administradores (usuario_id) values ('95000000-0000-4000-8000-000000000001');
insert into public.banca_provas_historicas (id, banca, prova_arquivo_path)
values ('95000000-0000-4000-8000-000000000002', 'Fixture COD-01', 'fixture.pdf');
insert into storage.objects (bucket_id, name) values
  ('banca-dna-historicos', '95000000-0000-4000-8000-000000000002/versions/95000000-0000-4000-8000-000000000003/prova.pdf');

select set_config('request.jwt.claim.sub', '95000000-0000-4000-8000-000000000001', true);
select set_config('request.jwt.claims', '{"sub":"95000000-0000-4000-8000-000000000001","role":"authenticated"}', true);

do $test$
declare
  v_prova constant uuid := '95000000-0000-4000-8000-000000000002';
  v_admin constant uuid := '95000000-0000-4000-8000-000000000001';
  v_doc constant uuid := '95000000-0000-4000-8000-000000000003';
  v_primeira jsonb;
  v_segunda jsonb;
begin
  perform public.banca_dna_registrar_versao_documento(
    v_doc, v_prova, 'prova', 'prova.pdf',
    v_prova::text || '/versions/' || v_doc::text || '/prova.pdf', repeat('e', 64), 100
  );

  v_primeira := public.banca_dna_revogar_documento(v_doc, 'Primeira revogacao');
  v_segunda := public.banca_dna_revogar_documento(v_doc, 'Segunda revogacao');

  if v_primeira->>'status' is distinct from 'revogado' then raise exception 'Primeira chamada deveria revogar: %', v_primeira; end if;
  if v_segunda->>'status' is distinct from 'ja_revogado' then raise exception 'Segunda chamada deveria ser idempotente: %', v_segunda; end if;
  if v_segunda->>'justificativa' is distinct from 'Primeira revogacao' then
    raise exception 'Segunda chamada nao deve sobrescrever a justificativa original';
  end if;
  if (select count(*) from public.banca_dna_documento_revogacoes where documento_id = v_doc) <> 1 then
    raise exception 'Revogacao duplicada';
  end if;
  if (select count(*) from public.banca_dna_documental_auditoria
      where documento_id = v_doc and evento = 'documento_versao_revogada') <> 1 then
    raise exception 'Auditoria de revogacao duplicada';
  end if;
  if exists (select 1 from public.banca_dna_documentos where id = v_doc and corrente) then
    raise exception 'Documento revogado deveria deixar de ser corrente';
  end if;
  if v_admin is null then raise exception 'Fixture invalida'; end if;
end;
$test$;

select 'OK_REVOGACAO_IDEMPOTENTE' as resultado;

rollback;
