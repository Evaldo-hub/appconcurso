import assert from 'node:assert/strict'
import { randomUUID } from 'node:crypto'
import { spawn, spawnSync } from 'node:child_process'
import test from 'node:test'
import { connectionGuardSql, psqlInvocation, stripGuardRows } from './psql-target'

const enabled = process.env.BANCA_DNA_LOCAL_TEST === '1'
// Must fail, not skip, when the target is not configured (see README).
if (!enabled) throw new Error('BANCA_DNA_LOCAL_TEST=1 is required; run via npm run test:integration')
const { psql, args, env: psqlEnv, expected } = enabled
  ? psqlInvocation()
  : { psql: 'psql', args: [] as string[], env: process.env, expected: { user: '', sessionUser: '', port: '', database: '' } }
// Fixtures are unique per run and carry the TESTE-COD05 marker. Audit rows are immutable (SEC-01),
// so they are not deleted: they remain identifiable by the marker and are reported at the end.
const admin = randomUUID()
const banca = `TESTE-COD05-CONC-${randomUUID()}`
const candidate = `{"status":"pending_review","versao_algoritmo":"banca-dna-estatistico-v1","banca":"${banca}","por_disciplina":[{"nome":"Direito"}],"por_area_profissional":[{"nome":"Juridica"}],"periodo_inicio":2020,"periodo_fim":2020,"quantidade_questoes":1,"proveniencia":{"registros":[{}]}}`
// DO block: sets the JWT claim without printing a row, so the output holds only the query result.
const claimSql = `do $claim$ begin perform set_config('request.jwt.claim.sub', '${admin}', false); end $claim$;`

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

test('aprovações concorrentes serializam o escopo e versão antiga não substitui nova', async () => {
  run(`insert into auth.users(id) values ('${admin}') on conflict do nothing;
    insert into public.administradores(usuario_id) values ('${admin}') on conflict do nothing;`)
  const create = `${claimSql}\nselect public.banca_dna_salvar_candidato('${candidate}'::jsonb);`
  const older = run(create)
  const newer = run(create)
  assert.match(older, /^[0-9a-f-]{36}$/)
  assert.match(newer, /^[0-9a-f-]{36}$/)
  try {
    const first = spawn(psql, [...args, '-f', '-'], { stdio: ['pipe', 'pipe', 'pipe'], env: psqlEnv })
    let firstErr = ''
    let firstOut = ''
    first.stderr.setEncoding('utf8').on('data', (data: string) => { firstErr += data })
    const locked = new Promise<void>((resolve, reject) => {
      first.stdout.setEncoding('utf8').on('data', (data: string) => {
        firstOut += data
        if (firstOut.includes('LOCKED')) resolve()
      })
      first.on('error', reject)
      first.on('exit', (code) => { if (!firstOut.includes('LOCKED')) reject(new Error(`lock failed: ${code} ${firstErr}`)) })
    })
    const finished = new Promise<number | null>((resolve, reject) => {
      first.on('error', reject)
      first.on('exit', resolve)
    })
    first.stdin.end(`${connectionGuardSql}
      begin;
      select set_config('request.jwt.claim.sub', '${admin}', true);
      select pg_advisory_xact_lock(hashtextextended(jsonb_build_array('${banca.toLowerCase()}','direito','juridica')::text,0));
      \\echo LOCKED
      select pg_sleep(1);
      select public.banca_dna_revisar('${newer}', 'approved', '');
      commit;
`)
    await locked
    const second = spawn(psql, [...args, '-f', '-'], { stdio: ['pipe', 'pipe', 'pipe'], env: psqlEnv })
    let secondErr = ''
    second.stderr.setEncoding('utf8').on('data', (data: string) => { secondErr += data })
    second.stdin.end(`${connectionGuardSql}\n${claimSql}\nselect public.banca_dna_revisar('${older}', 'approved', '');\n`)
    const secondExit = await new Promise<number | null>((resolve, reject) => {
      second.on('error', reject)
      second.on('exit', resolve)
    })
    assert.equal(await finished, 0, firstErr)
    assert.notEqual(secondExit, 0)
    // The newer-approval error only appears if the second transaction waited for the first commit.
    assert.match(secondErr, /Versao mais recente ja aprovada/)
    assert.equal(run(`select versao from public.banca_perfis where banca = '${banca}' and status = 'approved'`), '2')
    assert.equal(run(`select count(*) from public.banca_perfil_auditoria where perfil_id in ('${older}','${newer}')`), '3')
  } finally {
    // No DELETE: banca_perfil_auditoria is immutable (SEC-01). Residue is identified by banca and admin.
    console.log(`[banca-dna-cod05] residuo sintetico identificado: banca=${banca} admin=${admin}`)
  }
})
