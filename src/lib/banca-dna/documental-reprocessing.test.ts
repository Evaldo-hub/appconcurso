import assert from 'node:assert/strict'
import test from 'node:test'
import { collectReprocessingCandidatePages, createDocumentalReprocessingService } from './documental-reprocessing'

const task = '11111111-1111-4111-8111-111111111111'
const inventory = '22222222-2222-4222-8222-222222222222'
const created = '33333333-3333-4333-8333-333333333333'
const input = { tarefa_anterior_id: task, inventario_id: inventory, justificativa: ' Revisado ' }

test('reprocessamento valida os dados e não encaminha identidade administrativa', async () => {
  const calls: unknown[] = []
  const service = createDocumentalReprocessingService({
    authorize: async () => { calls.push('authorize') },
    reprocess: async (value) => { calls.push(value); return created },
    listCandidates: async () => [],
  })
  assert.equal(await service.reprocess(input), created)
  assert.deepEqual(calls, ['authorize', { ...input, justificativa: 'Revisado' }])
  await assert.rejects(service.reprocess({ ...input, administrador_id: created }))
  await assert.rejects(service.reprocess({ ...input, justificativa: ' ' }))
  await assert.rejects(service.reprocess({ ...input, inventario_id: 'invalid' }))
  assert.equal(calls.filter((call) => typeof call === 'object').length, 1)
})

test('reprocessamento não consulta o repositório sem autorização', async () => {
  let called = false
  const service = createDocumentalReprocessingService({
    authorize: async () => { throw new Error('ADMIN_REQUIRED') },
    reprocess: async () => { called = true; return created },
    listCandidates: async () => { called = true; return [] },
  })
  await assert.rejects(service.reprocess(input), /ADMIN_REQUIRED/)
  assert.equal(called, false)
})

test('reprocessamento propaga erro e rejeita identificador inválido retornado', async () => {
  const error = new Error('DATABASE_FAILED')
  const failing = createDocumentalReprocessingService({
    authorize: async () => {},
    reprocess: async () => { throw error },
    listCandidates: async () => [],
  })
  await assert.rejects(failing.reprocess(input), (caught) => caught === error)
  const malformed = createDocumentalReprocessingService({
    authorize: async () => {},
    reprocess: async () => 'not-a-uuid',
    listCandidates: async () => [],
  })
  await assert.rejects(malformed.reprocess(input))
})

test('candidatos de reprocessamento são validados e pertencem às tarefas solicitadas', async () => {
  const candidate = {
    tarefa_id: task,
    prova_id: created,
    documento_id: created,
    documento_versao: 1,
    documento_sha256: 'a'.repeat(64),
    inventario_id: inventory,
    inventario_estado: 'active',
    cobertura_completa: true,
  }
  const service = createDocumentalReprocessingService({
    authorize: async () => {},
    reprocess: async () => created,
    listCandidates: async () => [candidate],
  })
  assert.deepEqual(await service.listCandidates([task]), [candidate])
  await assert.rejects(service.listCandidates([task, task.toUpperCase()]))
  await assert.rejects(service.listCandidates([inventory]), /BANCA_DNA_REPROCESSING_UNEXPECTED_TASK/)
})

test('paginação não aceita truncamento nem mudanças silenciosas na lista de candidatos', async () => {
  const calls: number[] = []
  const rows = await collectReprocessingCandidatePages(async (start) => {
    calls.push(start)
    return { rows: start === 0 ? ['primeiro'] : ['segundo'], count: 2 }
  })
  assert.deepEqual(rows, ['primeiro', 'segundo'])
  assert.deepEqual(calls, [0, 1])
  await assert.rejects(collectReprocessingCandidatePages(async () => ({ rows: [], count: 1 })),
    /BANCA_DNA_REPROCESSING_LIST_INCOMPLETE/)
  await assert.rejects(collectReprocessingCandidatePages(async (start) =>
    ({ rows: ['valor'], count: start === 0 ? 2 : 3 })), /BANCA_DNA_REPROCESSING_LIST_CHANGED/)
  await assert.rejects(collectReprocessingCandidatePages(async () => ({ rows: [], count: null })))
})
