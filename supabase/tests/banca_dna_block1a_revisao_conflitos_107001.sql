-- Synthetic fixtures; requires the local harness and migrations through 107001.
begin;
insert into auth.users (id) values
  ('17000000-0000-4000-8000-000000000001'),
  ('17000000-0000-4000-8000-000000000002');
insert into public.administradores (usuario_id) values ('17000000-0000-4000-8000-000000000001');
insert into public.banca_provas_historicas (id, banca, prova_arquivo_path)
values ('27000000-0000-4000-8000-000000000001', 'Fixture revisoes', 'fixture-revisoes.pdf');
insert into public.banca_dna_documentos
  (id, prova_id, tipo, nome_original, caminho_privado, sha256, tamanho_bytes, enviado_por)
values ('37000000-0000-4000-8000-000000000001',
  '27000000-0000-4000-8000-000000000001', 'prova', 'fixture.pdf',
  'fixture-revisoes/prova.pdf', repeat('a',64), 100,
  '17000000-0000-4000-8000-000000000001');
insert into public.banca_dna_inventarios
  (id, prova_id, documento_id, documento_sha256, documento_versao, identificacao,
   fonte_url, total_paginas, quantidade_declarada, evidencia_pagina, evidencia, versao_regra, confirmado_por)
values ('47000000-0000-4000-8000-000000000001',
  '27000000-0000-4000-8000-000000000001', '37000000-0000-4000-8000-000000000001',
  repeat('a',64), 1, 'fixture', 'https://example.test/fixture.pdf', 2, 2, 1, 'indice', 'v1',
  '17000000-0000-4000-8000-000000000001');
insert into public.banca_dna_inventario_itens (inventario_id, numero)
select '47000000-0000-4000-8000-000000000001', n from generate_series(1,2) n;
insert into public.banca_dna_confirmacoes_formato
  (id, inventario_id, documento_sha256, modalidade, pagina_inicial, pagina_final,
   evidencia_pagina, evidencia, formato, versao_regra, confirmado_por)
select c.id, '47000000-0000-4000-8000-000000000001', repeat('a',64),
  case when c.id = '57000000-0000-4000-8000-000000000001'::uuid
    then 'documento' else 'questao' end,
  1, 1, 1, 'evidencia', 'multipla_escolha_ae', 'v1',
  '17000000-0000-4000-8000-000000000001'
from (values ('57000000-0000-4000-8000-000000000001'::uuid),
             ('57000000-0000-4000-8000-000000000002'::uuid)) c(id);
insert into public.banca_dna_confirmacao_itens (confirmacao_id, inventario_id, numero)
values
 ('57000000-0000-4000-8000-000000000001','47000000-0000-4000-8000-000000000001',1),
 ('57000000-0000-4000-8000-000000000001','47000000-0000-4000-8000-000000000001',2),
 ('57000000-0000-4000-8000-000000000002','47000000-0000-4000-8000-000000000001',1);
insert into public.banca_dna_confirmacao_evidencias
  (confirmacao_id, inventario_id, numero, parte, fragmento, pagina_pdf, trecho, criado_por)
select ci.confirmacao_id, ci.inventario_id, ci.numero, p.parte, 1, 1, p.parte,
  '17000000-0000-4000-8000-000000000001'
from public.banca_dna_confirmacao_itens ci
cross join unnest(array['enunciado','alternativa_A','alternativa_B','alternativa_C',
  'alternativa_D','alternativa_E']) p(parte)
where ci.inventario_id = '47000000-0000-4000-8000-000000000001';
insert into public.banca_dna_conflitos_documentais
  (id, inventario_id, numero, tipo, descricao, estado, criado_por)
values
 ('67000000-0000-4000-8000-000000000001','47000000-0000-4000-8000-000000000001',1,'local','conflito local','open','17000000-0000-4000-8000-000000000001'),
 ('67000000-0000-4000-8000-000000000002','47000000-0000-4000-8000-000000000001',1,'legado','legado','resolved','17000000-0000-4000-8000-000000000001'),
 ('67000000-0000-4000-8000-000000000003','47000000-0000-4000-8000-000000000001',null,'global','conflito global','open','17000000-0000-4000-8000-000000000001');
insert into public.banca_dna_resolucoes_conflito
  (conflito_id, decisao, justificativa, evidencia, resolvido_por)
values ('67000000-0000-4000-8000-000000000002','decisao antiga','historico',null,
  '17000000-0000-4000-8000-000000000001');

do $permissions$
begin
  if has_table_privilege('authenticated', 'public.banca_dna_conflito_revisoes', 'INSERT')
      or has_table_privilege('service_role', 'public.banca_dna_conflito_revisao_itens', 'INSERT')
      or has_function_privilege('anon', 'public.banca_dna_revisar_conflito(uuid,uuid,jsonb,text,text)', 'EXECUTE')
      or has_function_privilege('service_role', 'public.banca_dna_revisar_conflito(uuid,uuid,jsonb,text,text)', 'EXECUTE')
      or not has_function_privilege('authenticated', 'public.banca_dna_revisar_conflito(uuid,uuid,jsonb,text,text)', 'EXECUTE') then
    raise exception 'Unexpected direct privilege';
  end if;
end;
$permissions$;

set local role authenticated;
select set_config('request.jwt.claim.sub', '', true);
do $no_identity$
begin
  begin
    perform public.banca_dna_listar_revisoes_conflito('67000000-0000-4000-8000-000000000001');
    raise exception 'Missing identity was accepted';
  exception when insufficient_privilege then null; end;
end;
$no_identity$;
select set_config('request.jwt.claim.sub', '17000000-0000-4000-8000-000000000002', true);
do $no_admin$
begin
  begin
    perform public.banca_dna_revisar_conflito('67000000-0000-4000-8000-000000000001', null, '[]', 'x', 'x');
    raise exception 'Non-admin was accepted';
  exception when insufficient_privilege then null; end;
end;
$no_admin$;
select set_config('request.jwt.claim.sub', '17000000-0000-4000-8000-000000000001', true);
do $test$
declare
  inv uuid := '47000000-0000-4000-8000-000000000001';
  local_id uuid := '67000000-0000-4000-8000-000000000001';
  legacy_id uuid := '67000000-0000-4000-8000-000000000002';
  global_id uuid := '67000000-0000-4000-8000-000000000003';
  c1 uuid := '57000000-0000-4000-8000-000000000001';
  c2 uuid := '57000000-0000-4000-8000-000000000002';
  c3 uuid;
  r1 uuid;
  r2 uuid;
  rl uuid;
  rg uuid;
  legacy_token uuid;
  q1 jsonb := jsonb_build_object('numero',1,'aceitas',jsonb_build_array(c1),'rejeitadas',jsonb_build_array(c2));
  q1b jsonb := jsonb_build_object('numero',1,'aceitas',jsonb_build_array(c2),'rejeitadas',jsonb_build_array(c1));
  q2 jsonb := jsonb_build_object('numero',2,'aceitas',jsonb_build_array(c1),'rejeitadas','[]'::jsonb);
  fragments jsonb;
begin
  if public.banca_dna_cobertura_completa(inv) is distinct from false then raise exception 'Open conflicts passed'; end if;
  begin
    perform public.banca_dna_revisar_conflito(local_id,null,jsonb_build_array(q1),'justificativa',null);
    raise exception 'Missing evidence accepted';
  exception when invalid_parameter_value then null; end;
  begin
    perform public.banca_dna_revisar_conflito(global_id,null,jsonb_build_array(q1),'justificativa','evidencia');
    raise exception 'Incomplete global scope accepted';
  exception when invalid_parameter_value then null; end;
  begin
    perform public.banca_dna_revisar_conflito(local_id,null,jsonb_build_array(
      jsonb_build_object('numero',1,'aceitas',jsonb_build_array(c1,c1),'rejeitadas',jsonb_build_array(c2))),
      'justificativa','evidencia');
    raise exception 'Duplicate confirmation accepted';
  exception when check_violation then null; end;
  r1 := public.banca_dna_revisar_conflito(local_id,null,jsonb_build_array(q1),'justificativa','evidencia');
  if (select count(*) from public.banca_dna_listar_revisoes_conflito(local_id)) <> 1 then
    raise exception 'Revision history missing';
  end if;
  rg := public.banca_dna_revisar_conflito(global_id,null,jsonb_build_array(q1,q2),'justificativa','evidencia');
  if public.banca_dna_cobertura_completa(inv) is distinct from false then raise exception 'Legacy decision inferred'; end if;
  begin
    perform public.banca_dna_revisar_conflito(legacy_id,null,jsonb_build_array(q1),'revisao','evidencia');
    raise exception 'Legacy baseline omitted';
  exception when serialization_failure then null; end;
  legacy_token := public.banca_dna_token_revisao_conflito(legacy_id);
  rl := public.banca_dna_revisar_conflito(legacy_id,
    legacy_token,jsonb_build_array(q1),'nova revisao','nova evidencia');
  if not exists (
    select 1 from public.banca_dna_listar_revisoes_conflito(legacy_id) r
    where r.id = rl and r.resolucao_anterior_id = legacy_token
  ) then raise exception 'Legacy predecessor missing from history'; end if;
  if public.banca_dna_cobertura_completa(inv) is distinct from true then raise exception 'Structured decisions not accepted'; end if;
  r2 := public.banca_dna_revisar_conflito(local_id,r1,jsonb_build_array(q1b),'revisao','evidencia');
  if public.banca_dna_cobertura_completa(inv) is distinct from false then raise exception 'Inconsistent decisions accepted'; end if;
  begin
    perform public.banca_dna_revisar_conflito(local_id,r1,jsonb_build_array(q1),'obsoleta','evidencia');
    raise exception 'Stale predecessor accepted';
  exception when serialization_failure then null; end;
  if (select count(*) from public.banca_dna_listar_revisoes_conflito(local_id)) <> 2 then
    raise exception 'Revision history changed';
  end if;
  rl := public.banca_dna_revisar_conflito(legacy_id,rl,jsonb_build_array(q1b),'revisao','evidencia');
  rg := public.banca_dna_revisar_conflito(global_id,rg,jsonb_build_array(q1b,q2),'revisao','evidencia');
  if public.banca_dna_cobertura_completa(inv) is distinct from true then raise exception 'Consistent revisions rejected'; end if;
  select jsonb_agg(jsonb_build_object('numero',2,'parte',p.parte,'fragmento',1,
    'pagina_pdf',1,'trecho',p.parte)) into fragments
  from unnest(array['enunciado','alternativa_A','alternativa_B','alternativa_C',
    'alternativa_D','alternativa_E']) p(parte);
  c3 := public.banca_dna_confirmar_formato(inv, repeat('a',64), 'questao', array[2],
    1, 1, 1, 'evidencia', 'multipla_escolha_ae', 'v1', fragments);
  if exists (select 1 from public.banca_dna_cobertura_inventario(inv) where estado = 'coberta') then
    raise exception 'Stale global decision was accepted';
  end if;
  q2 := jsonb_build_object('numero',2,'aceitas',jsonb_build_array(c1),'rejeitadas',jsonb_build_array(c3));
  rg := public.banca_dna_revisar_conflito(global_id,rg,jsonb_build_array(q1b,q2),'revisao','evidencia');
  if public.banca_dna_cobertura_completa(inv) is distinct from true then raise exception 'Global revision rejected'; end if;
  perform public.banca_dna_revogar_confirmacao(c3, 'revogacao sintetica');
  if public.banca_dna_cobertura_completa(inv) is distinct from false then raise exception 'Revoked confirmation accepted'; end if;
end;
$test$;
reset role;

do $history$
begin
  if not exists (select 1 from public.banca_dna_resolucoes_conflito
      where conflito_id = '67000000-0000-4000-8000-000000000002'
        and decisao = 'decisao antiga' and evidencia is null) then
    raise exception 'Legacy history changed';
  end if;
  if (select count(*) from public.banca_dna_conflito_revisoes
      where conflito_id = '67000000-0000-4000-8000-000000000001') <> 2 then
    raise exception 'Unexpected revision count';
  end if;
  if (select count(*) from public.banca_dna_documental_auditoria
      where evento = 'conflito_resolvido'
        and detalhes->>'conflito_id' = '67000000-0000-4000-8000-000000000001'
        and detalhes ? 'revisao_id') <> 2 then
    raise exception 'Revision audit missing';
  end if;
  begin
    update public.banca_dna_conflito_revisoes set justificativa = 'alterada'
    where conflito_id = '67000000-0000-4000-8000-000000000001' and versao = 1;
    raise exception 'Revision was mutable';
  exception when check_violation then
    if sqlerrm is distinct from 'Registro documental de integridade e imutavel' then raise; end if;
  end;
end;
$history$;
rollback;
