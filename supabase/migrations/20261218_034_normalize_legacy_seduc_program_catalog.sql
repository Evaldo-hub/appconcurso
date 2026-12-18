-- Data-only, idempotency-guarded normalization of SEDUC 2026 legacy content.
-- Preserves conteudo_programatico and imports only active rows.

begin;

lock table public.conteudo_programatico, public.provas in share mode;

create temporary table appconcurso_seduc_catalog_seed on commit drop as
with normalized as (
  select
    cp.id as legacy_id,
    cp.concurso_id,
    cp.prova_id,
    normalize(regexp_replace(btrim(cp.disciplina), E'\\s+', ' ', 'g'), NFC) as disciplina,
    nullif(normalize(regexp_replace(btrim(cp.assunto), E'\\s+', ' ', 'g'), NFC), '') as assunto,
    nullif(normalize(regexp_replace(btrim(cp.subassunto), E'\\s+', ' ', 'g'), NFC), '') as subassunto,
    cp.disciplina_ordem,
    cp.assunto_ordem,
    cp.subassunto_ordem,
    cp.ordem
  from public.conteudo_programatico cp
  join public.concursos c on c.id = cp.concurso_id
  where c.nome = 'SEDUC - CONCURSO 2026'
    and c.orgao = 'SEDUC'
    and c.ano = 2026
    and cp.ativo = true
)
select
  n.*,
  encode(
    extensions.digest(
      '['
      || to_json(lower(normalize(n.disciplina, NFC)))::text
      || ','
      || coalesce(to_json(lower(normalize(n.assunto, NFC)))::text, 'null')
      || ','
      || coalesce(to_json(lower(normalize(n.subassunto, NFC)))::text, 'null')
      || ']',
      'sha256'
    ),
    'hex'
  ) as chave_canonica
from normalized n;

do $migration$
declare
  v_concurso_id bigint;
  v_matches integer;
begin
  select count(*), min(id)
    into v_matches, v_concurso_id
  from public.concursos
  where nome = 'SEDUC - CONCURSO 2026'
    and orgao = 'SEDUC'
    and ano = 2026;

  if v_matches <> 1 then
    raise exception 'NORMALIZACAO_SEDUC_IDENTIDADE_AMBIGUA';
  end if;

  if (select count(*) from appconcurso_seduc_catalog_seed) <> 1307
     or (select count(distinct chave_canonica) from appconcurso_seduc_catalog_seed) <> 252
     or (select count(distinct (prova_id, chave_canonica)) from appconcurso_seduc_catalog_seed) <> 1307
     or (select count(distinct prova_id) from appconcurso_seduc_catalog_seed) <> 26 then
    raise exception 'NORMALIZACAO_SEDUC_CONTAGENS_DIVERGENTES';
  end if;

  if exists (
    select 1
    from appconcurso_seduc_catalog_seed s
    left join public.provas p
      on p.id = s.prova_id
     and p.concurso_id = s.concurso_id
    where s.concurso_id <> v_concurso_id
       or p.id is null
       or nullif(btrim(s.disciplina), '') is null
       or (s.subassunto is not null and s.assunto is null)
       or coalesce(s.disciplina_ordem, 0) < 0
       or coalesce(s.assunto_ordem, 0) < 0
       or coalesce(s.subassunto_ordem, 0) < 0
       or coalesce(s.ordem, 0) < 0
  ) then
    raise exception 'NORMALIZACAO_SEDUC_FONTE_INVALIDA';
  end if;

  if exists (select 1 from public.conteudos_catalogo where concurso_id = v_concurso_id)
     or exists (select 1 from public.prova_conteudos where concurso_id = v_concurso_id) then
    raise exception 'NORMALIZACAO_SEDUC_CATALOGO_NORMALIZADO_JA_EXISTE';
  end if;
end;
$migration$;

with distinct_contents as (
  select distinct on (s.chave_canonica)
    s.concurso_id,
    s.disciplina,
    s.assunto,
    s.subassunto,
    s.chave_canonica
  from appconcurso_seduc_catalog_seed s
  order by
    s.chave_canonica,
    s.disciplina_ordem nulls last,
    s.assunto_ordem nulls last,
    s.subassunto_ordem nulls last,
    s.prova_id,
    s.ordem,
    s.legacy_id
)
insert into public.conteudos_catalogo (
  concurso_id,
  disciplina,
  assunto,
  subassunto,
  chave_canonica,
  versao_normalizacao,
  ativo
)
select
  d.concurso_id,
  d.disciplina,
  d.assunto,
  d.subassunto,
  d.chave_canonica,
  'canonical-v1',
  true
from distinct_contents d;

insert into public.prova_conteudos (
  prova_id,
  conteudo_id,
  concurso_id,
  ativo,
  disciplina_ordem,
  assunto_ordem,
  subassunto_ordem,
  ordem,
  origem
)
select
  s.prova_id,
  c.id,
  s.concurso_id,
  true,
  s.disciplina_ordem,
  s.assunto_ordem,
  s.subassunto_ordem,
  s.ordem,
  'legacy-conteudo-programatico-v1'
from appconcurso_seduc_catalog_seed s
join public.conteudos_catalogo c
  on c.concurso_id = s.concurso_id
 and c.chave_canonica = s.chave_canonica
order by s.prova_id, s.ordem, s.legacy_id;

do $verification$
declare
  v_concurso_id bigint;
  v_catalog_count integer;
  v_link_count integer;
begin
  select id into strict v_concurso_id
  from public.concursos
  where nome = 'SEDUC - CONCURSO 2026'
    and orgao = 'SEDUC'
    and ano = 2026;

  select count(*) into v_catalog_count
  from public.conteudos_catalogo
  where concurso_id = v_concurso_id and ativo = true;

  select count(*) into v_link_count
  from public.prova_conteudos
  where concurso_id = v_concurso_id and ativo = true;

  if v_catalog_count <> 252 or v_link_count <> 1307 then
    raise exception 'NORMALIZACAO_SEDUC_VERIFICACAO_FALHOU';
  end if;
end;
$verification$;

commit;
