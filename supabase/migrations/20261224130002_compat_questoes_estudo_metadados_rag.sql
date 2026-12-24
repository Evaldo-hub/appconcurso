-- Compatibilidade do schema de questoes_estudo com a RPC de persistência RAG.
alter table public.questoes_estudo
  add column if not exists arquivo_origem text null,
  add column if not exists tipo_origem text null,
  add column if not exists hash_questao text null;

create index if not exists questoes_estudo_hash_questao_idx
  on public.questoes_estudo (hash_questao)
  where hash_questao is not null;
