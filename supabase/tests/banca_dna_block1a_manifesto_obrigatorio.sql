-- COD-02: manifesto obrigatorio para conclusao de inventarios novos.
-- Requer migrations ate 20261222130003. Destino aceito: projeto de homologacao
-- iezoljmignjvnpbmlgzc, marcado pela variavel app.dna_ambiente (definida pelo runner).
-- Cadeia real e valida: prova -> storage -> versao -> inventario -> confirmacao
-- -> [manifesto] -> tarefa (solicitar_extracao) -> reserva -> lote -> concluir_prova.
-- Nenhum gatilho ou constraint e desabilitado. Cada caso roda numa subtransacao
-- e e desfeito ao fim; a transacao externa termina com rollback.
-- Casos: 1 sem manifesto (bloqueia); 2 manifesto atual (conclui);
-- 3 manifesto desatualizado apos alterar total_paginas (bloqueia);
-- 4 inventario legado com exige_manifesto = false (conclui).
do $guard$
begin
  if current_setting('app.dna_ambiente', true) is distinct from 'homologacao-iezoljmignjvnpbmlgzc' then
    raise exception 'Destino nao autorizado para o teste de manifesto obrigatorio';
  end if;
end;
$guard$;

begin;

-- A fila e global (banca_dna_reservar_tarefa escolhe a tarefa pendente mais antiga).
-- Se houver tarefa pendente preexistente, o teste abortaria em vez de reservar tarefa alheia.
do $pre$
begin
  if exists (select 1 from public.banca_dna_tarefas where status = 'pending') then
    raise exception 'Fila com tarefas pendentes preexistentes; abortando sem reservar tarefa alheia';
  end if;
  if exists (select 1 from auth.users where id = '99000000-0000-4000-8000-0000000000c1') then
    raise exception 'Fixture sintetica COD-02 ja existe; abortando sem alterar dados';
  end if;
end;
$pre$;

insert into auth.users (id) values ('99000000-0000-4000-8000-0000000000c1');
insert into public.administradores (usuario_id) values ('99000000-0000-4000-8000-0000000000c1');
select set_config('request.jwt.claim.sub', '99000000-0000-4000-8000-0000000000c1', true);
select set_config('request.jwt.claims', '{"sub":"99000000-0000-4000-8000-0000000000c1","role":"authenticated"}', true);

do $cod02$
declare
  v_hash constant text := repeat('d', 64);
  v_caso text;
  v_prova uuid;
  v_doc uuid;
  v_caminho text;
  v_rows integer;
  v_inv uuid;
  v_conf uuid;
  v_base jsonb;
  v_manifesto jsonb;
  v_manifesto_id uuid;
  v_verif jsonb;
  v_task uuid;
  v_job public.banca_dna_tarefas%rowtype;
  v_q jsonb;
  v_resultado jsonb;
  v_out text;
  v_n jsonb;
  v_extr integer;
  v_status text;
  v_rel text := '';
begin
  for v_caso in select unnest(array['1', '2', '3', '4']) loop
    v_prova := gen_random_uuid();
    v_doc := gen_random_uuid();
    v_caminho := v_prova::text || '/versions/' || v_doc::text || '/prova.pdf';
    v_out := null;
    v_manifesto_id := null;

    begin
      -- Cadeia de registros sintetica (banca marcada como teste).
      insert into public.banca_provas_historicas (id, banca, prova_arquivo_path)
      values (v_prova, 'TESTE-SINTETICO-COD02', v_caminho);
      insert into storage.objects (bucket_id, name)
      values ('banca-dna-historicos', v_caminho);

      perform public.banca_dna_registrar_versao_documento(
        v_doc, v_prova, 'prova', 'fixture-cod02.pdf', v_caminho, v_hash, 100
      );

      v_inv := public.banca_dna_registrar_inventario(
        v_doc, v_hash, 'Inventario COD02 caso ' || v_caso, 'https://teste.invalid/cod02',
        1, 1, array[1], 1, 'Questao conferida COD02', 'test-v1', '[]'::jsonb
      );

      select jsonb_agg(jsonb_build_object(
        'numero', 1, 'parte', p.parte, 'fragmento', 1,
        'pagina_pdf', 1, 'trecho', 'Evidencia sintetica COD02 ' || p.parte
      ) order by p.parte)
      into v_base
      from unnest(array['enunciado', 'alternativa_A', 'alternativa_B',
        'alternativa_C', 'alternativa_D', 'alternativa_E']::text[]) as p(parte);

      v_conf := public.banca_dna_confirmar_formato(
        v_inv, v_hash, 'questao', array[1], 1, 1, 1,
        'Conferencia COD02', 'multipla_escolha_ae', 'test-v1', v_base
      );
      if not public.banca_dna_cobertura_completa(v_inv) then
        raise exception 'Fixture invalida no caso %: cobertura incompleta', v_caso;
      end if;

      if v_caso = '4' then
        -- Estado legado: mesma regra aplicada pela migration 20261222130003 a inventarios existentes.
        update public.banca_dna_inventarios set exige_manifesto = false where id = v_inv;
        get diagnostics v_rows = row_count;
        if v_rows <> 1 then
          raise exception 'Caso 4: backfill legado afetou % linhas, esperado 1', v_rows;
        end if;
      end if;

      if v_caso in ('2', '3') then
        v_manifesto := public.banca_dna_gerar_manifesto_decisoes(v_inv);
        v_manifesto_id := (v_manifesto->>'manifesto_id')::uuid;
        if v_manifesto_id is null then
          raise exception 'Fixture invalida no caso %: manifesto nao gerado', v_caso;
        end if;
        v_verif := public.banca_dna_verificar_manifesto_decisoes(v_manifesto_id);
        if not (v_verif->>'integro')::boolean or not (v_verif->>'atual')::boolean then
          raise exception 'Caso %: manifesto recem-gerado nao esta integro e atual: %', v_caso, v_verif;
        end if;
      end if;

      if v_caso = '3' then
        -- Altera um campo que participa do payload do manifesto (total_paginas).
        update public.banca_dna_inventarios set total_paginas = 2 where id = v_inv;
        v_verif := public.banca_dna_verificar_manifesto_decisoes(v_manifesto_id);
        if not (v_verif->>'integro')::boolean or (v_verif->>'atual')::boolean then
          raise exception 'Caso 3: manifesto deveria estar integro e desatualizado: %', v_verif;
        end if;
      end if;

      -- Tarefa criada depois do inventario: o snapshot fica vinculado ao inventario.
      v_task := public.banca_dna_solicitar_extracao(v_prova);
      v_job := public.banca_dna_reservar_tarefa();
      if v_job.id is distinct from v_task then
        raise exception 'Fixture invalida no caso %: tarefa reservada diferente da criada', v_caso;
      end if;

      v_q := jsonb_build_object(
        'numero', 1,
        'enunciado', 'Questao sintetica COD02',
        'alternativas', jsonb_build_object(
          'A', 'Opcao A', 'B', 'Opcao B', 'C', 'Opcao C', 'D', 'Opcao D', 'E', 'Opcao E'
        ),
        'disciplina', null,
        'assunto', null,
        'origem', jsonb_build_object('pagina', 1, 'trecho', 'Questao sintetica COD02'),
        'incertezas', '[]'::jsonb
      );
      v_resultado := jsonb_build_object('questoes', jsonb_build_array(v_q), 'gabaritos', '[]'::jsonb);
      perform public.banca_dna_gravar_lote_prova_v2(
        v_task, v_job.execucao_id, v_doc, v_hash, 1, 1, 1, 'modelo-cod02', v_resultado
      );

      -- Conclusao pelo fluxo real. Bloqueio do manifesto e capturado apenas por SQLSTATE 23514 + mensagem.
      begin
        v_n := public.banca_dna_concluir_prova(v_task, v_job.execucao_id);
        v_out := 'CONCLUIU';
      exception when sqlstate '23514' then
        if sqlerrm like '%Manifesto%' then
          v_out := 'BLOQUEADO_MANIFESTO';
        else
          raise;
        end if;
      end;

      -- Resultado efetivo, independente da mensagem.
      select count(*) into v_extr from public.banca_dna_extracoes_concluidas where tarefa_id = v_task;
      select t.status into v_status from public.banca_dna_tarefas t where t.id = v_task;

      if v_caso in ('1', '3') then
        if v_out is distinct from 'BLOQUEADO_MANIFESTO' or v_extr is distinct from 0 or v_status is distinct from 'processing' then
          raise exception 'Caso %: esperado bloqueio por manifesto sem extracao; out=% extr=% status=%',
            v_caso, v_out, v_extr, v_status;
        end if;
      else
        if v_out is distinct from 'CONCLUIU' or (v_n->>'inserted')::integer is distinct from 1
          or v_extr is distinct from 1 or v_status is distinct from 'completed' then
          raise exception 'Caso %: esperado conclusao efetiva; out=% n=% extr=% status=%',
            v_caso, v_out, v_n, v_extr, v_status;
        end if;
      end if;

      v_rel := v_rel || format('CASO %s: %s extracoes=%s status=%s; ', v_caso, v_out, v_extr, v_status);

      -- Desfaz os registros deste caso (subtransacao).
      raise exception 'COD02_FIM_CASO';
    exception when others then
      if sqlerrm <> 'COD02_FIM_CASO' then
        raise;
      end if;
    end;
  end loop;

  raise notice 'COD02 %', v_rel;
end;
$cod02$;

select 'OK_MANIFESTO_OBRIGATORIO_COD02' as resultado;

rollback;
