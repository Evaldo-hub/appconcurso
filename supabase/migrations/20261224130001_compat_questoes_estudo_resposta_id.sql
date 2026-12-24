-- Compatibilidade da RPC persistir_questao_rag_aprovada com o schema legado.
-- A persistência RAG envia este campo como NULL; respostas efetivas continuam
-- sendo registradas em respostas_questoes.
alter table public.questoes_estudo
  add column if not exists resposta_id bigint null;
