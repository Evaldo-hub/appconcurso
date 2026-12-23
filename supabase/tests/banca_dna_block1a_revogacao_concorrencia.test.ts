import assert from 'node:assert/strict'
import { randomUUID } from 'node:crypto'
import test from 'node:test'
import { requireConcurrencyEnabled, run, sqlLiteral, startSession } from './psql-session'

requireConcurrencyEnabled()

type Fixture = { admin: string; proof: string; documento: string; tarefa: string }

function countOf(sql: string) {
  const match = run(`select 'CNT=' || (${sql});`).match(/CNT=(\d+)/)
  assert.ok(match, `count query did not return a CNT= line: ${sql}`)
  return Number(match[1])
}

function createFixture(withTask: boolean): Fixture {
  const fixture: Fixture = {
    admin: randomUUID(),
    proof: randomUUID(),
    documento: randomUUID(),
    tarefa: randomUUID(),
  }
  const path = `${fixture.proof}/versions/${fixture.documento}/prova.pdf`
  const taskSql = withTask
    ? `
      insert into public.banca_dna_tarefas (id, prova_id, operacao, solicitado_por, criado_em)
        values (${sqlLiteral(fixture.tarefa)}, ${sqlLiteral(fixture.proof)}, 'extrair_prova',
          ${sqlLiteral(fixture.admin)}, clock_timestamp());
      insert into public.banca_dna_tarefa_documentos
        (tarefa_id, prova_id, tipo, documento_id, documento_versao, documento_sha256, caminho_privado, tamanho_bytes)
        select ${sqlLiteral(fixture.tarefa)}, prova_id, tipo, id, 1, sha256, caminho_privado, tamanho_bytes
        from public.banca_dna_documentos where id = ${sqlLiteral(fixture.documento)};`
    : ''
  run(`
    begin;
    insert into auth.users (id) values (${sqlLiteral(fixture.admin)});
    insert into public.administradores (usuario_id) values (${sqlLiteral(fixture.admin)});
    insert into public.banca_provas_historicas (id, banca, prova_arquivo_path)
      values (${sqlLiteral(fixture.proof)}, ${sqlLiteral(`TESTE-COD05-REV-${fixture.proof}`)}, ${sqlLiteral(path)});
    insert into storage.objects (bucket_id, name)
      values ('banca-dna-historicos', ${sqlLiteral(path)});
    set local role authenticated;
    select set_config('request.jwt.claim.sub', ${sqlLiteral(fixture.admin)}, true);
    select public.banca_dna_registrar_versao_documento(
      ${sqlLiteral(fixture.documento)}, ${sqlLiteral(fixture.proof)}, 'prova', 'fixture-rev.pdf',
      ${sqlLiteral(path)}, ${sqlLiteral('c'.repeat(64))}, 100
    );
    reset role;
    ${taskSql}
    commit;
  `)
  return fixture
}

// One independent psql session that revokes the document while holding its locks until `hold` seconds pass.
function revokeSession(fixture: Fixture, justificativa: string, marker: string, hold: number) {
  return startSession(`
    begin;
    set local role authenticated;
    select set_config('request.jwt.claim.sub', ${sqlLiteral(fixture.admin)}, true);
    select public.banca_dna_revogar_documento(${sqlLiteral(fixture.documento)}, ${sqlLiteral(justificativa)});
    \\echo ${marker}
    select pg_sleep(${hold});
    commit;
  `)
}

function parseStatuses(output: string) {
  return [...output.matchAll(/"status": "(revogado|ja_revogado)"/g)].map((match) => match[1]).sort()
}

test('Block 1A: duas revogacoes simultaneas do mesmo documento geram uma unica revogacao', async () => {
  const fixture = createFixture(false)
  try {
    const first = revokeSession(fixture, 'TESTE-COD05 revogacao A', 'REVOKE_A_HELD', 2)
    await first.waitFor('REVOKE_A_HELD')
    const second = revokeSession(fixture, 'TESTE-COD05 revogacao B', 'REVOKE_B_HELD', 0)

    assert.equal(await first.done, 0, first.error)
    assert.equal(await second.done, 0, second.error)
    assert.deepEqual(parseStatuses(first.output + second.output), ['ja_revogado', 'revogado'],
      'exatamente uma chamada deve gravar a revogacao e a concorrente deve retornar o estado existente')
    assert.equal(countOf(`select count(*) from public.banca_dna_documento_revogacoes where documento_id = ${sqlLiteral(fixture.documento)}`), 1)
    assert.equal(countOf(`select count(*) from public.banca_dna_documental_auditoria
      where documento_id = ${sqlLiteral(fixture.documento)} and evento = 'documento_versao_revogada'`), 1,
      'a auditoria da revogacao nao pode ser duplicada')
  } finally {
    console.log(`[banca-dna-cod05-rev] residuo sintetico (imutavel): admin=${fixture.admin} proof=${fixture.proof} documento=${fixture.documento}`)
  }
})

test('Block 1A: revogacao em curso impede reserva da tarefa vinculada ao documento', async () => {
  assert.equal(countOf(`select count(*) from public.banca_dna_tarefas where status = 'pending'`), 0,
    'Abortando: existem tarefas pendentes fora do fixture sintetico (banca_dna_reservar_tarefa e global)')
  const fixture = createFixture(true)
  try {
    const revoke = revokeSession(fixture, 'TESTE-COD05 revogacao vs reserva', 'REVOKE_HELD', 2)
    await revoke.waitFor('REVOKE_HELD')
    const reservation = run(`
      begin;
      set local role service_role;
      select id from public.banca_dna_reservar_tarefa();
      rollback;
    `)
    assert.ok(!reservation.includes(fixture.tarefa), 'a tarefa bloqueada pela revogacao nao pode ser reservada')

    assert.equal(await revoke.done, 0, revoke.error)
    const state = run(`select status || '|' || coalesce(ultimo_erro, '-') || '|' || coalesce(execucao_id::text, '-')
      from public.banca_dna_tarefas where id = ${sqlLiteral(fixture.tarefa)}`)
    assert.match(state, /failed\|DOCUMENT_REVOKED\|-/)
  } finally {
    console.log(`[banca-dna-cod05-rev] residuo sintetico (imutavel): admin=${fixture.admin} proof=${fixture.proof} tarefa=${fixture.tarefa}`)
  }
})

test('Block 1A: revogacao concorrente com tarefa ja reservada registra a execucao afetada', async () => {
  assert.equal(countOf(`select count(*) from public.banca_dna_tarefas where status = 'pending'`), 0,
    'Abortando: existem tarefas pendentes fora do fixture sintetico (banca_dna_reservar_tarefa e global)')
  const fixture = createFixture(true)
  try {
    const reservation = startSession(`
      begin;
      set local role service_role;
      select id || '|' || execucao_id from public.banca_dna_reservar_tarefa();
      \\echo RESERVATION_HELD
      select pg_sleep(2);
      commit;
    `)
    await reservation.waitFor('RESERVATION_HELD')
    const match = reservation.output.match(new RegExp(`${fixture.tarefa}\\|([0-9a-f-]{36})`))
    assert.ok(match, `reserva nao devolveu a tarefa do fixture: ${reservation.error}`)
    const execucao = match[1]

    const revoke = revokeSession(fixture, 'TESTE-COD05 revogacao com reserva ativa', 'REVOKE_HELD', 0)
    assert.equal(await reservation.done, 0, reservation.error)
    assert.equal(await revoke.done, 0, revoke.error)

    assert.match(run(`select status || '|' || coalesce(ultimo_erro, '-') || '|' || coalesce(execucao_id::text, '-')
      from public.banca_dna_tarefas where id = ${sqlLiteral(fixture.tarefa)}`), /failed\|DOCUMENT_REVOKED\|-/)
    assert.equal(countOf(`select count(*) from public.banca_dna_tarefa_revisoes_documentais
      where tarefa_id = ${sqlLiteral(fixture.tarefa)} and execucao_id = ${sqlLiteral(execucao)}
        and codigo = 'DOCUMENTO_REVOGADO'`), 1, 'a execucao reservada deve ser registrada na revisao')
    assert.equal(countOf(`select count(*) from public.banca_dna_tarefa_auditoria
      where tarefa_id = ${sqlLiteral(fixture.tarefa)} and status_novo = 'failed'
        and erro = 'DOCUMENT_REVOKED' and execucao_id = ${sqlLiteral(execucao)}`), 1,
      'a transicao para failed deve ter exatamente uma linha de auditoria')
  } finally {
    console.log(`[banca-dna-cod05-rev] residuo sintetico (imutavel): admin=${fixture.admin} proof=${fixture.proof} tarefa=${fixture.tarefa}`)
  }
})
