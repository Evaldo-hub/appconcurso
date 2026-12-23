import assert from 'node:assert/strict'
import { randomUUID } from 'node:crypto'
import { spawn, spawnSync } from 'node:child_process'
import test from 'node:test'
import { connectionGuardSql, psqlInvocation, stripGuardRows } from './psql-target'

const enabled = process.env.BANCA_DNA_QUEUE_LOCAL_TEST === '1'
// Must fail, not skip, when the target is not configured (see README).
if (!enabled) throw new Error('BANCA_DNA_QUEUE_LOCAL_TEST=1 is required; run via npm run test:integration')
const { psql, args, env: psqlEnv, expected } = enabled
  ? psqlInvocation()
  : { psql: 'psql', args: [] as string[], env: process.env, expected: { user: '', sessionUser: '', port: '', database: '' } }
// Unique per run; banca carries the TESTE-COD05 marker. Audit rows are immutable (SEC-01) and are not deleted.
const admin = randomUUID()
const exam = randomUUID()
const documento = randomUUID()
const banca = `TESTE-COD05-FILA-${randomUUID()}`
const documentPath = `${exam}/versions/${documento}/prova.pdf`

function verifyConnection(output: string) {
  const rows = output.split(/\r?\n/).filter((line) => line.startsWith('CONNECTION_GUARD|'))
  assert.equal(rows.length, 1, 'every psql connection must emit exactly one endpoint guard row')
  const [, user, database, port] = rows[0].split('|')
  assert.equal(user, expected.sessionUser)
  assert.equal(database, expected.database)
  assert.equal(port, expected.port)
}

function run(sql: string) {
  // -f - reads the script from stdin; the -c guard arguments run first, in order.
  const result = spawnSync(psql, [...args, '-f', '-'], {
    encoding: 'utf8',
    env: psqlEnv,
    input: `${connectionGuardSql}\n${sql}\n`,
  })
  if (result.error) throw result.error
  if (result.status !== 0) throw new Error(result.stderr || `psql exited with status ${result.status}`)
  verifyConnection(result.stdout)
  return stripGuardRows(result.stdout)
}

test('reservas concorrentes ignoram linha bloqueada e não recebem a mesma tarefa', async () => {
  // reservar_tarefa e global (tarefa pendente mais antiga de qualquer banca): aborta se houver tarefas pendentes alheias.
  // Tarefas em processing nao bloqueiam a reserva e nao sao verificadas globalmente.
  assert.equal(run("select count(*) from public.banca_dna_tarefas where status = 'pending'"), '0',
    'Abortando: existem tarefas pendentes fora do fixture sintetico')
  let firstTask = ''
  let secondTask = ''
  let primaryFailure: unknown
  try {
    run(`insert into auth.users(id) values ('${admin}');
      insert into public.administradores(usuario_id) values ('${admin}');
      insert into public.banca_provas_historicas(id,banca,prova_arquivo_path) values ('${exam}','${banca}','${documentPath}');
      insert into public.banca_dna_documentos(id,prova_id,tipo,nome_original,caminho_privado,sha256,tamanho_bytes,enviado_por)
        values ('${documento}','${exam}','prova','fixture.pdf','${documentPath}','${'c'.repeat(64)}',100,'${admin}');`)
    run(`select public.banca_dna_enfileirar('${admin}','${exam}','extrair_prova');
      select public.banca_dna_enfileirar('${admin}','${exam}','extrair_gabarito');`)
    const first = spawn(psql, [...args, '-f', '-'], { stdio: ['pipe', 'pipe', 'pipe'], env: psqlEnv })
    let error = ''
    let output = ''
    first.stderr.setEncoding('utf8').on('data', (data: string) => { error += data })
    const ready = new Promise<void>((resolve, reject) => {
      first.stdout.setEncoding('utf8').on('data', (data: string) => {
        output += data
        if (output.includes('LOCKED')) resolve()
      })
      first.on('error', reject)
      first.on('exit', (code) => { if (!output.includes('LOCKED')) reject(new Error(`Worker falhou: ${code} ${error}`)) })
    })
    const done = new Promise<number | null>((resolve, reject) => {
      first.on('error', reject)
      first.on('exit', resolve)
    })
    first.stdin.end(`${connectionGuardSql}
      begin;
      set local role service_role;
      select id from public.banca_dna_reservar_tarefa();
      \\echo LOCKED
      select pg_sleep(2);
      commit;
`)
    await ready
    secondTask = run(`begin; set local role service_role; select id from public.banca_dna_reservar_tarefa(); commit;`)
    assert.equal(await done, 0, error)
    verifyConnection(output)
    firstTask = stripGuardRows(output).split(/\r?\n/).map((line) => line.trim()).find((line) => /^[0-9a-f-]{36}$/i.test(line)) ?? ''
    assert.match(firstTask, /^[0-9a-f-]{36}$/)
    assert.match(secondTask, /^[0-9a-f-]{36}$/)
    assert.notEqual(firstTask, secondTask, 'concurrent reservations must not return the same task')
    // Counts are scoped to this exam: other rows in the database are not part of the test.
    assert.equal(run(`select count(*) from public.banca_dna_tarefas where prova_id='${exam}' and status='processing'`), '2')
    assert.equal(run(`select count(*) from public.banca_dna_tarefa_auditoria where tarefa_id in ('${firstTask}','${secondTask}') and status_novo='processing'`), '2')
  } catch (error) {
    primaryFailure = error
    throw error
  } finally {
    // Audit rows are immutable (SEC-01), so tasks are finalized through the RPC, never deleted.
    // A cleanup error must not replace the test failure that is already propagating.
    try {
      finalizeExamTasks()
      console.log(`[banca-dna-cod05] fixtures sinteticas finalizadas: exam=${exam} admin=${admin} documento=${documento}`)
    } catch (cleanupError) {
      if (primaryFailure === undefined) throw cleanupError
      console.error('[banca-dna-cod05] limpeza falhou apos falha primaria:', cleanupError)
    }
  }
})

// Finalizes only this exam's tasks as failed. Retries while the RPC requeues them (tentativas < 3).
// Aborts if the global queue holds a pending task outside this exam, since banca_dna_reservar_tarefa() is global.
function finalizeExamTasks() {
  run(`do $$
  declare r record; v_t public.banca_dna_tarefas%rowtype; i integer := 0;
  begin
    if exists (select 1 from public.banca_dna_tarefas where status = 'pending' and prova_id <> '${exam}') then
      raise exception 'Abortando limpeza: tarefa pendente alheia na fila';
    end if;
    for r in select id, execucao_id from public.banca_dna_tarefas where prova_id = '${exam}' and status = 'processing' loop
      perform public.banca_dna_finalizar_tarefa(r.id, r.execucao_id, 'TESTE_COD05_RESIDUO');
    end loop;
    while exists (select 1 from public.banca_dna_tarefas where prova_id = '${exam}' and status = 'pending') loop
      i := i + 1;
      if i > 10 then raise exception 'Limite de iteracoes excedido na limpeza'; end if;
      set local role service_role;
      select * into v_t from public.banca_dna_reservar_tarefa();
      if v_t.prova_id is distinct from '${exam}'::uuid then
        raise exception 'Reserva retornou tarefa alheia durante a limpeza';
      end if;
      perform public.banca_dna_finalizar_tarefa(v_t.id, v_t.execucao_id, 'TESTE_COD05_RESIDUO');
    end loop;
  end $$;`)
  assert.equal(run(`select count(*) from public.banca_dna_tarefas where prova_id='${exam}' and status in ('pending','processing')`), '0',
    'Limpeza deixou tarefas sinteticas pendentes ou em processamento')
}
