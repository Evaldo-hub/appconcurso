import assert from 'node:assert/strict'
import { randomUUID } from 'node:crypto'
import test from 'node:test'
import { requireConcurrencyEnabled, run, sqlLiteral, startSession, verifyConnection } from './psql-session'

requireConcurrencyEnabled()

test('Block 1A reservations and document activation serialize on two guarded local connections', async () => {
  const admin = randomUUID()
  const proof = randomUUID()
  const documentV1 = randomUUID()
  const documentV2 = randomUUID()
  const taskA = randomUUID()
  const taskB = randomUUID()
  const taskIds: string[] = [taskA, taskB]
  const pathV1 = `${proof}/versions/${documentV1}/prova.pdf`
  const pathV2 = `${proof}/versions/${documentV2}/prova.pdf`
  const hashV1 = 'a'.repeat(64)
  const hashV2 = 'b'.repeat(64)
  let primaryFailure: unknown
  try {
    assert.equal(run("select count(*) from public.banca_dna_tarefas where status = 'pending'"), '0',
      'Abortando: existem tarefas pendentes fora do fixture sintetico (banca_dna_reservar_tarefa e global)')
    run(`
      begin;
      insert into auth.users (id) values (${sqlLiteral(admin)});
      insert into public.administradores (usuario_id) values (${sqlLiteral(admin)});
      insert into public.banca_provas_historicas (id, banca, prova_arquivo_path)
        values (${sqlLiteral(proof)}, ${sqlLiteral(`TESTE-COD05-DOC-${proof}`)}, ${sqlLiteral(pathV1)});
      insert into storage.objects (bucket_id, name) values
        ('banca-dna-historicos', ${sqlLiteral(pathV1)}),
        ('banca-dna-historicos', ${sqlLiteral(pathV2)});
      set local role authenticated;
      select set_config('request.jwt.claim.sub', ${sqlLiteral(admin)}, true);
      select public.banca_dna_registrar_versao_documento(
        ${sqlLiteral(documentV1)}, ${sqlLiteral(proof)}, 'prova', 'fixture-v1.pdf',
        ${sqlLiteral(pathV1)}, ${sqlLiteral(hashV1)}, 100
      );
      select public.banca_dna_registrar_versao_documento(
        ${sqlLiteral(documentV2)}, ${sqlLiteral(proof)}, 'prova', 'fixture-v2.pdf',
        ${sqlLiteral(pathV2)}, ${sqlLiteral(hashV2)}, 100
      );
      reset role;
      insert into public.banca_dna_tarefas
        (id, prova_id, operacao, solicitado_por, criado_em)
      values
        (${sqlLiteral(taskA)}, ${sqlLiteral(proof)}, 'extrair_prova',
          ${sqlLiteral(admin)}, clock_timestamp() - interval '1 second'),
        (${sqlLiteral(taskB)}, ${sqlLiteral(proof)}, 'extrair_gabarito',
          ${sqlLiteral(admin)}, clock_timestamp());
      commit;
    `)
    const reserveFirst = startSession(`
      begin;
      set local role service_role;
      select id from public.banca_dna_reservar_tarefa();
      \\echo RESERVATION_HELD
      select pg_sleep(2);
      rollback;
    `)
    await reserveFirst.waitFor('RESERVATION_HELD')
    const firstReserved = reserveFirst.output
      .split(/\r?\n/)
      .map((line) => line.trim())
      .find((line) => taskIds.includes(line))
    assert.ok(firstReserved, `first connection did not reserve a fixture task: ${reserveFirst.output}`)

    const reserveSecondOutput = run(`
      begin;
      set local role service_role;
      select id from public.banca_dna_reservar_tarefa();
      rollback;
    `)
    const secondReserved = reserveSecondOutput
      .split(/\r?\n/)
      .map((line) => line.trim())
      .find((line) => taskIds.includes(line))
    assert.ok(secondReserved, `second connection did not reserve the other fixture task: ${reserveSecondOutput}`)
    assert.notEqual(firstReserved, secondReserved, 'concurrent reservations must not return the same task')
    assert.equal(await reserveFirst.done, 0, reserveFirst.error)
    verifyConnection(reserveFirst.output)

    const activationFirst = startSession(`
      begin;
      set local role authenticated;
      select set_config('request.jwt.claim.sub', ${sqlLiteral(admin)}, true);
      select public.banca_dna_ativar_versao_documento(${sqlLiteral(documentV2)});
      \\echo ACTIVATION_HELD
      select pg_sleep(2);
      commit;
    `)
    await activationFirst.waitFor('ACTIVATION_HELD')

    const activationSecond = startSession(`
      begin;
      set local role authenticated;
      select set_config('request.jwt.claim.sub', ${sqlLiteral(admin)}, true);
      select public.banca_dna_ativar_versao_documento(${sqlLiteral(documentV2)});
      commit;
    `)
    const secondActivationStatus = await activationSecond.done
    verifyConnection(activationSecond.output)
    assert.notEqual(secondActivationStatus, 0, 'only one concurrent activation of the same version should succeed')
    assert.match(activationSecond.error, /Versao documental ja esta corrente/i)
    assert.equal(await activationFirst.done, 0, activationFirst.error)
    verifyConnection(activationFirst.output)

    const finalState = run(`
      select count(*) filter (where corrente)::text || '|' ||
        coalesce((bool_and(corrente) filter (where id = ${sqlLiteral(documentV2)}))::text, 'false')
      from public.banca_dna_documentos
      where prova_id = ${sqlLiteral(proof)} and tipo = 'prova';
    `).split(/\r?\n/).find((line) => /^\d+\|/.test(line))
    assert.equal(finalState, '1|true', 'the second version must be the single current document')
  } catch (error) {
    primaryFailure = error
    throw error
  } finally {
    // Fixture tasks were inserted directly (no audit rows), so they are removed by their exact ids.
    // Only rows still pending are deleted; documents are kept because their audit rows are immutable (SEC-01).
    try {
      run(`delete from public.banca_dna_tarefas
        where id in (${sqlLiteral(taskA)}, ${sqlLiteral(taskB)}) and status = 'pending'
          and not exists (select 1 from public.banca_dna_tarefa_auditoria a where a.tarefa_id = banca_dna_tarefas.id);`)
    } catch (cleanupError) {
      // A cleanup failure must not hide the test's own failure.
      if (primaryFailure === undefined) throw cleanupError
      console.error(`[banca-dna-cod05] limpeza falhou apos erro primario: ${String(cleanupError)}`)
    }
    console.log(`[banca-dna-cod05] residuo sintetico: admin=${admin} proof=${proof} documentos=${documentV1},${documentV2}`)
  }
})
