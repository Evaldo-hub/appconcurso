-- The original two-column unique index does not deduplicate proof-only
-- imports because a NULL answer hash is distinct for each index entry.
-- Abort explicitly if existing proof-only records already violate the new rule.
lock table public.banca_dna_importacoes in share mode;

do $preflight$
declare
  v_duplicate_hashes bigint;
begin
  select count(*) into v_duplicate_hashes
  from (
    select i.dados->'prova'->>'sha256'
    from public.banca_dna_importacoes i
    where i.dados->'prova'->>'sha256' is not null
      and (
        jsonb_typeof(i.dados->'gabarito') is null
        or jsonb_typeof(i.dados->'gabarito') = 'null'
      )
    group by i.dados->'prova'->>'sha256'
    having count(*) > 1
  ) duplicates;

  if v_duplicate_hashes > 0 then
    raise exception
      'Cannot enforce proof-only import deduplication: % duplicate proof hash group(s) already exist; reconcile records before retrying',
      v_duplicate_hashes;
  end if;
end;
$preflight$;

create unique index banca_dna_importacao_prova_sem_gabarito_unica
  on public.banca_dna_importacoes ((dados->'prova'->>'sha256'))
  where jsonb_typeof(dados->'gabarito') is null
     or jsonb_typeof(dados->'gabarito') = 'null';
