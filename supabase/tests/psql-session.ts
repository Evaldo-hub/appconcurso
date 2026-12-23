import assert from 'node:assert/strict'
import { spawn, spawnSync } from 'node:child_process'
import { connectionGuardSql, psqlInvocation, stripGuardRows } from './psql-target'

export const enabled = process.env.BANCA_DNA_BLOCK1A_CONCURRENCY_TEST === '1'

// Concurrency tests must fail, not skip, when the target is not configured (see README).
export function requireConcurrencyEnabled() {
  if (!enabled) {
    throw new Error('BANCA_DNA_BLOCK1A_CONCURRENCY_TEST=1 is required; run via npm run test:integration')
  }
}

export const { psql, args, env: psqlEnv, expected } = enabled
  ? psqlInvocation()
  : { psql: 'psql', args: [] as string[], env: process.env, expected: { user: '', sessionUser: '', port: '', database: '' } }

export function sqlLiteral(value: string) {
  return `'${value.replaceAll("'", "''")}'`
}

export function verifyConnection(output: string) {
  const rows = output.split(/\r?\n/).filter((line) => line.startsWith('CONNECTION_GUARD|'))
  assert.equal(rows.length, 1, 'every psql connection must emit exactly one endpoint guard row')
  const [, user, database, port] = rows[0].split('|')
  assert.equal(user, expected.sessionUser)
  assert.equal(database, expected.database)
  assert.equal(port, expected.port)
}

// Returns only query results: guard rows are removed so callers can parse UUIDs and counts.
export function run(sql: string) {
  // -f - reads the script from stdin; -c guard arguments run first, in order (a bare -c would skip stdin).
  const result = spawnSync(psql, [...args, '-f', '-'], {
    encoding: 'utf8',
    env: psqlEnv,
    input: `${connectionGuardSql}\n${sql}\n`,
  })
  if (result.error) throw result.error
  if (result.status !== 0) {
    throw new Error(result.stderr || `psql exited with status ${result.status}`)
  }
  verifyConnection(result.stdout)
  return stripGuardRows(result.stdout)
}

export type Session = {
  output: string
  error: string
  done: Promise<number | null>
  waitFor(marker: string): Promise<void>
}

// Each session is an independent psql process (its own PostgreSQL connection and transaction).
export function startSession(sql: string): Session {
  const child = spawn(psql, [...args, '-f', '-'], {
    stdio: ['pipe', 'pipe', 'pipe'],
    env: psqlEnv,
  })
  const session: Session = {
    output: '',
    error: '',
    done: Promise.resolve(null),
    waitFor: async () => {},
  }
  const outputListeners = new Set<(output: string) => void>()
  child.stdout.setEncoding('utf8').on('data', (data: string) => {
    session.output += data
    for (const listener of outputListeners) listener(session.output)
  })
  child.stderr.setEncoding('utf8').on('data', (data: string) => {
    session.error += data
  })
  session.done = new Promise<number | null>((resolve, reject) => {
    child.on('error', reject)
    child.on('exit', resolve)
  })
  session.waitFor = (marker: string) => new Promise<void>((resolve, reject) => {
    if (session.output.includes(marker)) {
      resolve()
      return
    }
    const timer = setTimeout(() => {
      outputListeners.delete(onOutput)
      reject(new Error(`Timed out waiting for ${marker}: ${session.error}`))
    }, 10_000)
    const onOutput = (output: string) => {
      if (!output.includes(marker)) return
      clearTimeout(timer)
      outputListeners.delete(onOutput)
      resolve()
    }
    outputListeners.add(onOutput)
    session.done.then((code) => {
      if (session.output.includes(marker)) return
      clearTimeout(timer)
      outputListeners.delete(onOutput)
      reject(new Error(`psql exited before ${marker} (status ${code}): ${session.error}`))
    }, reject)
  })
  child.stdin.end(`${connectionGuardSql}\n${sql}\n`)
  return session
}
