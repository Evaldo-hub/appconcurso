// Runs the DNA database tests against an explicitly configured PostgreSQL target.
// Usage: node scripts/run-banca-dna-db-tests.mjs <sql|integration>
// Configuration comes only from environment variables (see supabase/tests/README.md).
// Missing configuration or a failing test exits non-zero; nothing is skipped silently.
import { spawnSync } from 'node:child_process'
import path from 'node:path'
import { fileURLToPath } from 'node:url'

const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..')
const testsDir = path.join(root, 'supabase', 'tests')

// Guarded SQL tests. banca_dna_block1a_harness.sql is setup and is run manually.
const SQL_TESTS = [
  'banca_dna_block1a_4_1_sem_heranca.sql',
  'banca_dna_block1a_4_2_modelo_atual.sql',
  'banca_dna_block1a_4_3_manifesto.sql',
  'banca_dna_block1a_4_4_revogacao_reprocessamento.sql',
  'banca_dna_block1a_a02_optional_answer.sql',
  'banca_dna_block1a_a03_snapshot.sql',
  'banca_dna_block1a_a05_inventory.sql',
  'banca_dna_block1a_atestacao_admin.sql',
  'banca_dna_block1a_auditoria_fk_truncate.sql',
  'banca_dna_block1a_consulta_conflitos.sql',
  'banca_dna_block1a_importacao_rollback.sql',
  'banca_dna_block1a_json_estrito.sql',
  'banca_dna_block1a_manifesto_obrigatorio.sql',
  'banca_dna_block1a_privilegios.sql',
  'banca_dna_block1a_reprocessamento.sql',
  'banca_dna_block1a_revisao_conflitos_107001.sql',
  'banca_dna_block1a_revogacao_idempotente.sql',
  'banca_dna_review.sql',
]

const INTEGRATION_TESTS = [
  'banca_dna_block1a_concorrencia.test.ts',
  'banca_dna_block1a_revogacao_concorrencia.test.ts',
  'banca_dna_concurrency.test.ts',
  'banca_dna_queue_concurrency.test.ts',
]

function fail(message) {
  console.error(`[banca-dna-db] ${message}`)
  process.exit(2)
}

function required(name) {
  const value = process.env[name]?.trim()
  if (!value) fail(`${name} is required. See README.md, "Testes de banco do DNA".`)
  return value
}

function guardArgs(sessionUser, port, ambiente) {
  // Mirrors guardArgs in supabase/tests/psql-target.ts (this runner is plain .mjs).
  const safeValue = /^[A-Za-z0-9_.-]+$/
  if (!safeValue.test(sessionUser)) fail('BANCA_DNA_PSQL_SESSION_USER contains unsupported characters')
  if (!/^\d+$/.test(port)) fail('BANCA_DNA_PSQL_PORT must be numeric')
  const args = ['-c', `SET app.dna_expected_user = '${sessionUser}'`, '-c', `SET app.dna_expected_port = '${port}'`]
  if (ambiente) {
    if (!safeValue.test(ambiente)) fail('BANCA_DNA_PSQL_AMBIENTE contains unsupported characters')
    args.push('-c', `SET app.dna_ambiente = '${ambiente}'`)
  }
  return args
}

function psqlEnvAndArgs() {
  const host = required('BANCA_DNA_PSQL_HOST')
  const port = required('BANCA_DNA_PSQL_PORT')
  const user = required('BANCA_DNA_PSQL_USER')
  const database = process.env.BANCA_DNA_PSQL_DATABASE?.trim() || 'postgres'
  const psql = process.env.BANCA_DNA_PSQL?.trim() || 'psql'
  // See psql-target.ts: the guard expects session_user, which may differ from the pooler login user.
  const sessionUser = process.env.BANCA_DNA_PSQL_SESSION_USER?.trim() || user
  const ambiente = process.env.BANCA_DNA_PSQL_AMBIENTE?.trim() || undefined
  const env = { ...process.env }
  delete env.PGSERVICE
  delete env.PGSERVICEFILE
  // Guard values go on the command line as -c SET, because the pooler drops PGOPTIONS.
  const args = [
    '-X', '-q', '-w', '-v', 'ON_ERROR_STOP=1', '-h', host, '-p', port, '-U', user, '-d', database,
    ...guardArgs(sessionUser, port, ambiente),
  ]
  return { psql, args, env }
}

function runSql() {
  const { psql, args, env } = psqlEnvAndArgs()
  const probe = spawnSync(psql, ['--version'], { encoding: 'utf8' })
  if (probe.error) fail(`psql not available (${psql}): ${probe.error.message}`)
  for (const file of SQL_TESTS) {
    console.log(`[banca-dna-db] sql: ${file}`)
    const result = spawnSync(psql, [...args, '-f', path.join(testsDir, file)], { env, stdio: 'inherit' })
    if (result.status !== 0) fail(`SQL test failed: ${file} (exit ${result.status})`)
  }
}

function runIntegration() {
  // Each integration test reads its own target through supabase/tests/psql-target.ts.
  const files = INTEGRATION_TESTS.map((file) => path.join(testsDir, file))
  const env = {
    ...process.env,
    BANCA_DNA_BLOCK1A_CONCURRENCY_TEST: '1',
    BANCA_DNA_LOCAL_TEST: '1',
    BANCA_DNA_QUEUE_LOCAL_TEST: '1',
  }
  required('BANCA_DNA_PSQL_HOST')
  required('BANCA_DNA_PSQL_PORT')
  required('BANCA_DNA_PSQL_USER')
  // Serial execution: banca_dna_reservar_tarefa() is global, so parallel files would reserve each other's tasks.
  const result = spawnSync(process.execPath, ['--import', 'tsx', '--test', '--test-concurrency=1', ...files], { env, stdio: 'inherit' })
  if (result.status !== 0) fail(`integration tests failed (exit ${result.status})`)
}

const mode = process.argv[2]
if (mode === 'sql') runSql()
else if (mode === 'integration') runIntegration()
else fail('usage: node scripts/run-banca-dna-db-tests.mjs <sql|integration>')
