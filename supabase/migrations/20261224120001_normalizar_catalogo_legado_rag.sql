-- Sincroniza conteúdos legados para o catálogo usado pelos selects e pelo RAG.
-- Idempotente: não altera o catálogo normalizado já existente.
with seed as (
  select cp.concurso_id, cp.prova_id,
    normalize(regexp_replace(btrim(cp.disciplina), E'\\s+', ' ', 'g'), NFC) as disciplina,
    nullif(normalize(regexp_replace(btrim(cp.assunto), E'\\s+', ' ', 'g'), NFC), '') as assunto,
    nullif(normalize(regexp_replace(btrim(cp.subassunto), E'\\s+', ' ', 'g'), NFC), '') as subassunto,
    cp.disciplina_ordem, cp.assunto_ordem, cp.subassunto_ordem, cp.ordem
  from public.conteudo_programatico cp
  join public.provas p on p.id = cp.prova_id and p.concurso_id = cp.concurso_id
  where cp.ativo = true and nullif(btrim(cp.disciplina), '') is not null
)
insert into public.conteudos_catalogo (
  concurso_id, disciplina, assunto, subassunto, chave_canonica, versao_normalizacao, ativo
)
select distinct on (s.concurso_id, s.disciplina, s.assunto, s.subassunto)
  s.concurso_id,
  s.disciplina,
  s.assunto,
  s.subassunto,
  encode(extensions.digest(
    '[' || to_json(lower(normalize(s.disciplina, NFC)))::text || ',' ||
    coalesce(to_json(lower(normalize(s.assunto, NFC)))::text, 'null') || ',' ||
    coalesce(to_json(lower(normalize(s.subassunto, NFC)))::text, 'null') || ']',
    'sha256'
  ), 'hex'),
  'canonical-v1',
  true
from seed s
where not exists (
  select 1 from public.conteudos_catalogo c
  where c.concurso_id = s.concurso_id
    and c.disciplina = s.disciplina
    and c.assunto is not distinct from s.assunto
    and c.subassunto is not distinct from s.subassunto
)
order by s.concurso_id, s.disciplina, s.assunto, s.subassunto, s.prova_id, s.ordem;

with seed as (
  select cp.concurso_id, cp.prova_id,
    normalize(regexp_replace(btrim(cp.disciplina), E'\\s+', ' ', 'g'), NFC) as disciplina,
    nullif(normalize(regexp_replace(btrim(cp.assunto), E'\\s+', ' ', 'g'), NFC), '') as assunto,
    nullif(normalize(regexp_replace(btrim(cp.subassunto), E'\\s+', ' ', 'g'), NFC), '') as subassunto,
    cp.disciplina_ordem, cp.assunto_ordem, cp.subassunto_ordem, cp.ordem
  from public.conteudo_programatico cp
  join public.provas p on p.id = cp.prova_id and p.concurso_id = cp.concurso_id
  where cp.ativo = true and nullif(btrim(cp.disciplina), '') is not null
)
insert into public.prova_conteudos (
  prova_id, conteudo_id, concurso_id, ativo, disciplina_ordem, assunto_ordem, subassunto_ordem, ordem, origem
)
select distinct on (s.prova_id, c.id)
  s.prova_id, c.id, s.concurso_id, true,
  s.disciplina_ordem, s.assunto_ordem, s.subassunto_ordem, s.ordem,
  'legacy-conteudo-programatico-v1'
from seed s
join public.conteudos_catalogo c
  on c.concurso_id = s.concurso_id
 and c.disciplina = s.disciplina
 and c.assunto is not distinct from s.assunto
 and c.subassunto is not distinct from s.subassunto
where not exists (
  select 1 from public.prova_conteudos pc
  where pc.prova_id = s.prova_id and pc.conteudo_id = c.id
)
order by s.prova_id, c.id, s.ordem;

