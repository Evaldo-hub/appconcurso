// Shared psql target for the DNA database tests.
// Connection data comes only from the environment; nothing is hardcoded and
// no password is read or printed here (libpq uses PGPASSWORD or .pgpass).
// Missing variables throw instead of skipping, so a misconfigured run fails.

export type PsqlInvocation = {
  psql: string
  args: string[]
  env: NodeJS.ProcessEnv
  expected: { user: string; sessionUser: string; port: string; database: string }
}

function required(name: string): string {
  const value = process.env[name]?.trim()
  if (!value) {
    throw new Error(`${name} is required by this database test; see README.md, "Testes de banco do DNA"`)
  }
  return value
}

const SAFE_VALUE = /^[A-Za-z0-9_.-]+$/
const SAFE_PORT = /^\d+$/

// Expected values are passed as `psql -c "SET ..."` arguments, not PGOPTIONS.
// Supavisor (pooler) drops custom startup parameters, so PGOPTIONS arrives as NULL.
// psql runs -c and -f arguments in command-line order within the same session.
export function guardArgs(sessionUser: string, port: string, ambiente?: string): string[] {
  if (!SAFE_VALUE.test(sessionUser)) throw new Error('BANCA_DNA_PSQL_SESSION_USER contains unsupported characters')
  if (!SAFE_PORT.test(port)) throw new Error('BANCA_DNA_PSQL_PORT must be numeric')
  const args = [
    '-c',
    `SET app.dna_expected_user = '${sessionUser}'`,
    '-c',
    `SET app.dna_expected_port = '${port}'`,
  ]
  if (ambiente) {
    if (!SAFE_VALUE.test(ambiente)) throw new Error('BANCA_DNA_PSQL_AMBIENTE contains unsupported characters')
    args.push('-c', `SET app.dna_ambiente = '${ambiente}'`)
  }
  return args
}

// Runs first on every connection: fails the session if it is not the expected target,
// then prints one CONNECTION_GUARD row that callers strip from returned values.
export const connectionGuardSql = `
do $connection_guard$
begin
  if session_user is distinct from current_setting('app.dna_expected_user', true)
      or current_database() <> 'postgres'
      or current_setting('port') is distinct from current_setting('app.dna_expected_port', true) then
    raise exception 'Refusing unexpected PostgreSQL target';
  end if;
end;
$connection_guard$;
select 'CONNECTION_GUARD|' || session_user || '|' || current_database() || '|'
  || current_setting('port');
`

// Removes guard rows so that only query results remain (used before parsing UUIDs or counts).
export function stripGuardRows(output: string): string {
  return output
    .split(/\r?\n/)
    .filter((line) => line.length > 0 && !line.startsWith('CONNECTION_GUARD|'))
    .join('\n')
    .trim()
}

export function psqlInvocation(): PsqlInvocation {
  const host = required('BANCA_DNA_PSQL_HOST')
  const port = required('BANCA_DNA_PSQL_PORT')
  const user = required('BANCA_DNA_PSQL_USER')
  const database = process.env.BANCA_DNA_PSQL_DATABASE?.trim() || 'postgres'
  const psql = process.env.BANCA_DNA_PSQL?.trim() || 'psql'
  // Supavisor (pooler) logs in as "postgres.<ref>" but reports session_user "postgres".
  // BANCA_DNA_PSQL_SESSION_USER lets the guard expect the reported value; it defaults to the login user.
  const sessionUser = process.env.BANCA_DNA_PSQL_SESSION_USER?.trim() || user

  // The SQL guard compares session_user, port and database with these values.
  // BANCA_DNA_PSQL_AMBIENTE is optional and only used by the homologation-marked tests.
  const env: NodeJS.ProcessEnv = { ...process.env }
  delete env.PGSERVICE
  delete env.PGSERVICEFILE
  const ambiente = process.env.BANCA_DNA_PSQL_AMBIENTE?.trim() || undefined

  return {
    psql,
    args: [
      '-X', '-q', '-t', '-A', '-w', '-v', 'ON_ERROR_STOP=1',
      '-h', host, '-p', port, '-U', user, '-d', database,
      ...guardArgs(sessionUser, port, ambiente),
    ],
    env,
    expected: { user, sessionUser, port, database },
  }
}
