-- Preenche o campo legado obrigatório de questao_fontes a partir do documento RAG.
create or replace function public.preencher_arquivo_origem_questao_fonte()
returns trigger
language plpgsql
security invoker
set search_path = pg_catalog, pg_temp
as $$
begin
  if nullif(trim(new.arquivo_origem), '') is null then
    select coalesce(nullif(trim(d.arquivo_origem), ''), nullif(trim(m.arquivo_origem), ''))
      into new.arquivo_origem
    from public.documents d
    join public.materiais_concurso m on m.id = d.material_id
    where d.id = new.document_id;
  end if;
  if nullif(trim(new.arquivo_origem), '') is null then
    raise exception 'Arquivo de origem não encontrado para o document_id %', new.document_id
      using errcode = '23502';
  end if;
  return new;
end;
$$;

drop trigger if exists questao_fontes_preencher_arquivo_origem on public.questao_fontes;
create trigger questao_fontes_preencher_arquivo_origem
before insert on public.questao_fontes
for each row execute function public.preencher_arquivo_origem_questao_fonte();
