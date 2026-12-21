import assert from 'node:assert/strict'
import { createHash } from 'node:crypto'
import test from 'node:test'
import { runHistoricalWorkerOnce, type HistoricalWorkerDependencies } from './historical-worker'

const id = '11111111-1111-4111-8111-111111111111'
const data = new TextEncoder().encode('%PDF-example')
const sha256 = createHash('sha256').update(data).digest('hex')
const docs = ['prova', 'gabarito'].map((tipo) => ({ id, tipo, caminho_privado: tipo, sha256, tamanho_bytes: data.length }))

function harness(overrides: Partial<HistoricalWorkerDependencies> = {}) {
  const calls: string[] = []
  const deps: HistoricalWorkerDependencies = {
    async recover() { calls.push('recover') },
    async reserve() { calls.push('reserve'); return { id, execucao_id: id, prova_id: id, operacao: 'extrair_prova' } },
    async renew() { calls.push('renew') },
    async documents() { return docs },
    async download(path) { calls.push(`download:${path}`); return data },
    async readPages() { return { pages: [{ pagina: 1, texto: 'Questão 1: Enunciado.' }], totalPages: 1, nextPage: null } },
    model: { async generate() { return { text: JSON.stringify({ questoes: [{ numero: 1, enunciado: 'Enunciado.', alternativas: { A: null, B: null, C: null, D: null, E: null }, disciplina: null, assunto: null, origem: { pagina: 1, trecho: 'Enunciado.' }, incertezas: [] }], gabaritos: [] }), model: 'teste' } } },
    async saveBatch() { calls.push('save') },
    async finish() { calls.push('finish'); return 1 },
    async fail(_task, _execution, code) { calls.push(`fail:${code}`) },
    ...overrides,
  }
  return { deps, calls }
}

test('verifica ambos PDFs, renova lease e persiste antes da conclusão', async () => {
  const { deps, calls } = harness()
  assert.deepEqual(await runHistoricalWorkerOnce(deps), { status: 'completed', taskId: id, inserted: 1 })
  assert.deepEqual(calls, ['recover', 'reserve', 'renew', 'download:prova', 'download:gabarito', 'renew', 'renew', 'save', 'finish'])
})

test('hash divergente ou storage indisponível não chamam Gemini nem conclusão', async () => {
  for (const overrides of [
    { async download() { return new TextEncoder().encode('%PDF-corrupt') } },
    { async download() { throw new Error('storage') } },
  ]) {
    const { deps, calls } = harness(overrides)
    await assert.rejects(runHistoricalWorkerOnce(deps), /WORKER_FAILED/)
    assert.equal(calls.includes('finish'), false)
    assert.equal(calls.includes('save'), false)
    assert.equal(calls.some((call) => call.startsWith('fail:')), true)
  }
})

test('falha Gemini e lease perdido impedem escrita e propagam falha', async () => {
  const first = harness({ model: { async generate() { throw new Error('Gemini') } } })
  await assert.rejects(runHistoricalWorkerOnce(first.deps), /GEMINI_EXTRACTION/)
  assert.ok(first.calls.includes('fail:GEMINI_EXTRACTION'))
  assert.ok(!first.calls.includes('save'))
  const second = harness({ async renew() { throw new Error('lease') } })
  await assert.rejects(runHistoricalWorkerOnce(second.deps), /INVALID_TASK/)
  assert.ok(!second.calls.includes('save'))
})

test('sem tarefa retorna idle e erro de auditoria é explicitamente propagado', async () => {
  assert.deepEqual(await runHistoricalWorkerOnce(harness({ async reserve() { return null } }).deps), { status: 'idle' })
  const { deps } = harness({ async documents() { throw new Error('db') }, async fail() { throw new Error('audit') } })
  await assert.rejects(runHistoricalWorkerOnce(deps), /FAILURE_REPORT_FAILED/)
})
