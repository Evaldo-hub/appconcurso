-- Somente banco local descartavel; dados exclusivamente sinteticos.
begin;
insert into auth.users (id) values ('11111111-1111-4111-8111-111111111111');
insert into public.administradores (usuario_id) values ('11111111-1111-4111-8111-111111111111');
insert into public.banca_provas_historicas (id, banca, prova_arquivo_path)
  values ('22222222-2222-4222-8222-222222222222', 'Banca ficticia', 'teste.pdf');
insert into public.banca_dna_documentos (id, prova_id, tipo, nome_original, caminho_privado, sha256, tamanho_bytes)
  values
    ('33333333-3333-4333-8333-333333333333', '22222222-2222-4222-8222-222222222222',
      'prova', 'teste.pdf', 'teste.pdf', repeat('a', 64), 100),
    ('44444444-4444-4444-8444-444444444444', '22222222-2222-4222-8222-222222222222',
      'prova', 'teste2.pdf', 'teste2.pdf', repeat('b', 64), 100);

set local role service_role;
do $test$
declare
  admin constant uuid := '11111111-1111-4111-8111-111111111111';
  documento constant uuid := '33333333-3333-4333-8333-333333333333';
  documento2 constant uuid := '44444444-4444-4444-8444-444444444444';
  numeros integer[] := array(select generate_series(1, 60));
  inv uuid;
  inv2 uuid;
  conflito uuid;
  conflito_pagina uuid;
  outra uuid;
begin
  if has_table_privilege('authenticated', 'public.banca_dna_inventarios', 'select')
      or has_table_privilege('service_role', 'public.banca_dna_inventarios', 'insert')
      or has_function_privilege('anon', 'public.banca_dna_cobertura_completa(uuid)', 'execute') then
    raise exception 'Grants excessivos';
  end if;
  begin
    perform public.banca_dna_registrar_inventario(null, documento, repeat('a',64), 'Teste',
      'https://example.test', 20, 60, numeros, 1, 'Evidencia', 'v1', '[]');
    raise exception 'Inventario sem responsavel aceito';
  exception when insufficient_privilege then null; end;
  begin
    perform public.banca_dna_registrar_inventario(admin, documento, repeat('b',64), 'Teste',
      'https://example.test', 20, 60, numeros, 1, 'Evidencia', 'v1', '[]');
    raise exception 'Hash divergente aceito';
  exception when invalid_parameter_value then null; end;
  begin
    perform public.banca_dna_registrar_inventario(admin, documento, repeat('a',64), 'Teste',
      'https://example.test', 20, 60, numeros[1:59], 1, 'Evidencia', 'v1', '[]');
    raise exception 'Inventario com lacuna aceito';
  exception when invalid_parameter_value then null; end;
  begin
    perform public.banca_dna_registrar_inventario(admin, documento, repeat('a',64), 'Teste',
      'https://example.test', 20, 60, numeros[1:59] || 1, 1, 'Evidencia', 'v1', '[]');
    raise exception 'Numero duplicado aceito';
  exception when invalid_parameter_value then null; end;
  begin
    perform public.banca_dna_registrar_inventario(admin, documento, repeat('a',64), 'Teste',
      'https://example.test', 20, 60, numeros, 1, '', 'v1', '[]');
    raise exception 'Inventario sem evidencia aceito';
  exception when invalid_parameter_value then null; end;
  inv := public.banca_dna_registrar_inventario(admin, documento, repeat('a',64), 'Teste',
    'https://example.test', 20, 60, numeros, 1, 'Evidencia', 'v1',
    '[{"tipo":"discursiva","descricao":"fora do escopo objetivo","pagina_inicial":17,"pagina_final":17}]');
  if (select count(*) from public.banca_dna_inventario_itens where inventario_id = inv) <> 60
      or (select count(*) from public.banca_dna_inventario_exclusoes where inventario_id = inv) <> 1
      or public.banca_dna_cobertura_completa(inv) then
    raise exception 'Inventario inicial invalido';
  end if;
  begin
    perform public.banca_dna_confirmar_formato(admin, inv, repeat('b',64), 'documento',
      numeros, 3, 16, 1, 'Evidencia', 'multipla_escolha_ae', 'v1');
    raise exception 'Confirmacao com hash divergente aceita';
  exception when invalid_parameter_value then null; end;
  begin
    perform public.banca_dna_confirmar_formato(null, inv, repeat('a',64), 'documento',
      numeros, 3, 16, 1, 'Evidencia', 'multipla_escolha_ae', 'v1');
    raise exception 'Confirmacao sem responsavel aceita';
  exception when insufficient_privilege then null; end;
  begin
    perform public.banca_dna_confirmar_formato(admin, inv, repeat('a',64), 'documento',
      numeros, 3, 16, 1, '', 'multipla_escolha_ae', 'v1');
    raise exception 'Confirmacao sem evidencia aceita';
  exception when invalid_parameter_value then null; end;
  begin
    perform public.banca_dna_confirmar_formato(admin, inv, repeat('a',64), 'documento',
      numeros, 3, 16, 1, E'\t\n', 'multipla_escolha_ae', 'v1');
    raise exception 'Confirmacao com evidencia em branco aceita';
  exception when invalid_parameter_value then null; end;
  begin
    perform public.banca_dna_confirmar_formato(admin, inv, repeat('a',64), 'questao',
      array[61], 3, 3, 1, 'Evidencia', 'multipla_escolha_ae', 'v1');
    raise exception 'Questao fora do inventario aceita';
  exception when invalid_parameter_value then null; end;
  perform public.banca_dna_confirmar_formato(admin, inv, repeat('a',64), 'documento',
    numeros[1:30], 3, 16, 1, 'Evidencia', 'multipla_escolha_ae', 'v1');
  perform public.banca_dna_confirmar_formato(admin, inv, repeat('a',64), 'paginas',
    numeros[31:59], 10, 16, 1, 'Evidencia', 'multipla_escolha_ae', 'v1');
  if (select count(*) from public.banca_dna_cobertura_inventario(inv) where estado = 'coberta') <> 59
      or public.banca_dna_cobertura_completa(inv) then raise exception '59/60 aceito'; end if;
  perform public.banca_dna_confirmar_formato(admin, inv, repeat('a',64), 'questao',
    array[60], 16, 16, 1, 'Evidencia', 'multipla_escolha_ae', 'v1');
  if not public.banca_dna_cobertura_completa(inv)
      or (public.banca_dna_cobertura_relatorio(inv)->>'complete')::boolean is not true then
    raise exception '60/60 nao reconhecido';
  end if;
  conflito_pagina := public.banca_dna_confirmar_formato(admin, inv, repeat('a',64), 'questao',
    array[60], 3, 3, 1, 'Evidencia', 'multipla_escolha_ae', 'v1');
  if (select estado from public.banca_dna_cobertura_inventario(inv) where numero = 60) <> 'conflitante' then
    raise exception 'Paginas contraditorias nao bloquearam a questao';
  end if;
  conflito := public.banca_dna_confirmar_formato(admin, inv, repeat('a',64), 'questao',
    array[1], 3, 3, 1, 'Evidencia', 'outro', 'v1');
  if public.banca_dna_cobertura_completa(inv)
      or (select estado from public.banca_dna_cobertura_inventario(inv) where numero = 1) <> 'conflitante' then
    raise exception 'Conflito nao bloqueou cobertura';
  end if;
  perform public.banca_dna_revogar_confirmacao(admin, conflito, 'Revisao humana');
  if public.banca_dna_cobertura_completa(inv)
      or (select estado from public.banca_dna_inventarios where id = inv) <> 'review_required'
      or (select estado from public.banca_dna_confirmacoes_formato where id = conflito) <> 'revoked'
      or (select estado from public.banca_dna_confirmacoes_formato where id = conflito_pagina) <> 'active'
      or not exists (select 1 from public.banca_dna_documental_auditoria
        where confirmacao_id = conflito and evento = 'confirmacao_revogada' and justificativa = 'Revisao humana') then
    raise exception 'Revogacao nao preservou historico ou revisao';
  end if;
  inv2 := public.banca_dna_registrar_inventario(admin, documento2, repeat('b',64), 'Outra versao',
    'https://example.test', 20, 60, numeros, 1, 'Evidencia', 'v1', '[]');
  if public.banca_dna_cobertura_completa(inv) or public.banca_dna_cobertura_completa(inv2)
      or (select estado from public.banca_dna_inventarios where id = inv) <> 'superseded'
      or (select count(*) from public.banca_dna_cobertura_inventario(inv2) where estado = 'sem_cobertura') <> 60 then
    raise exception 'Versao nova reutilizou cobertura indevidamente';
  end if;
  outra := public.banca_dna_confirmar_formato(admin, inv2, repeat('b',64), 'documento',
    numeros, 3, 16, 1, 'Evidencia', 'multipla_escolha_ae', 'v1');
  if not public.banca_dna_cobertura_completa(inv2) then raise exception 'Cobertura nova incompleta'; end if;
  perform public.banca_dna_revogar_confirmacao(admin, conflito_pagina, 'Revisao de versao anterior');
  if public.banca_dna_cobertura_completa(inv2)
      or (select estado from public.banca_dna_inventarios where id = inv2) <> 'review_required'
      or not exists (select 1 from public.banca_dna_documental_auditoria
        where inventario_id = inv2 and evento = 'revisao_exigida') then
    raise exception 'Revogacao antiga nao exigiu revisao da prova atual';
  end if;
  perform public.banca_dna_revogar_confirmacao(admin, outra, 'Nova revisao');
  if public.banca_dna_cobertura_completa(inv2) then raise exception 'Revogacao nao bloqueou'; end if;
end;
$test$;
reset role;
do $test$
declare
  admin constant uuid := '11111111-1111-4111-8111-111111111111';
  documento constant uuid := '33333333-3333-4333-8333-333333333333';
  inv uuid;
begin
  inv := public.banca_dna_registrar_inventario(admin, documento, repeat('a',64), 'Teste',
    'https://example.test', 20, 1, array[1], 1, 'Evidencia', 'v1', '[]');
  perform public.banca_dna_confirmar_formato(admin, inv, repeat('a',64), 'questao',
    array[1], 3, 3, 1, 'Evidencia', 'multipla_escolha_ae', 'v1');
  update public.banca_dna_documentos set sha256 = repeat('c',64) where id = documento;
  if public.banca_dna_cobertura_completa(inv)
      or (select estado from public.banca_dna_cobertura_inventario(inv) where numero = 1) <> 'documento_divergente' then
    raise exception 'Alteracao privilegiada do hash nao bloqueou a cobertura';
  end if;
end;
$test$;
rollback;
