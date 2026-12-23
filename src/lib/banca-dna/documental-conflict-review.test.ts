import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { join } from 'node:path'
import test from 'node:test'
import {
  createDocumentalConflictReviewService,
  type DocumentalConflictReviewRepository,
} from './documental-conflict-review'

const admin = '11111111-1111-4111-8111-111111111111'
const proofId = '22222222-2222-4222-8222-222222222222'
const inventoryId = '33333333-3333-4333-8333-333333333333'
const conflictId = '44444444-4444-4444-8444-444444444444'
const confirmationA = '55555555-5555-4555-8555-555555555555'
const confirmationB = '66666666-6666-4666-8666-666666666666'
const revisionId = '77777777-7777-4777-8777-777777777777'

const conflict = {
  conflito_id: conflictId,
  prova_id: proofId,
  inventario_id: inventoryId,
  numero: 1,
  tipo: 'divergencia',
  descricao: 'Duas confirmações para a questão',
  estado: 'open',
  criado_em: '2026-12-22T12:00:00Z',
  token_revisao: null,
  resolucao_historica: null,
  revisoes: [],
  questoes: [{
    numero: 1,
    confirmacoes: [
      {
        id: confirmationA, modalidade: 'questao', pagina_inicial: 4, pagina_final: 5,
        formato: 'multipla_escolha_ae', versao_regra: 'v1', documento_sha256: 'a'.repeat(64),
        multipagina_atestada: true,
        evidencias: [{
          parte: 'enunciado', fragmento: 1, pagina_pdf: 4, pagina_impressa: null,
          trecho: 'Trecho de evidência A',
        }],
      },
      {
        id: confirmationB, modalidade: 'questao', pagina_inicial: 4, pagina_final: 4,
        formato: 'multipla_escolha_ae', versao_regra: 'v1', documento_sha256: 'a'.repeat(64),
        multipagina_atestada: false,
        evidencias: [{
          parte: 'enunciado', fragmento: 1, pagina_pdf: 4, pagina_impressa: '3',
          trecho: 'Trecho de evidência B',
        }],
      },
    ],
    integridade: null,
    ultima_revisao: null,
  }],
}
const localSummary = { ...conflict, questoes: [] }
const resolvedSummary = {
  ...localSummary,
  conflito_id: '88888888-8888-4888-8888-888888888888',
  estado: 'resolved',
  token_revisao: revisionId,
}

function setup(options: {
  authorize?: () => Promise<{ id: string }>
  current?: unknown
  summaries?: unknown
} = {}) {
  const calls: unknown[][] = []
  const repository: DocumentalConflictReviewRepository = {
    async listConflictReviews(offset) {
      calls.push(['list', offset])
      return options.summaries ?? [localSummary, resolvedSummary]
    },
    async getConflictReview(id) {
      calls.push(['get', id])
      return options.current ?? [conflict]
    },
    async reviewConflict(value) {
      calls.push(['review', value])
      return revisionId
    },
  }
  const service = createDocumentalConflictReviewService({
    authorize: options.authorize ?? (async () => ({ id: admin })),
    repository: () => repository,
  })
  return { calls, service }
}

test('lista conflitos estruturados, candidatos e histórico sob autorização', async () => {
  const { calls, service } = setup()
  assert.deepEqual(await service.list(), [localSummary, resolvedSummary])
  assert.deepEqual(await service.get(conflictId), conflict)
  assert.deepEqual(calls, [['list', 0], ['get', conflictId]])
})

test('preserva literalmente os espaços da evidência e rejeita trechos vazios ou em branco', async () => {
  const withEvidence = (trecho: string) => ({
    ...conflict,
    questoes: [{
      ...conflict.questoes[0],
      confirmacoes: [{
        ...conflict.questoes[0].confirmacoes[0],
        evidencias: [{ ...conflict.questoes[0].confirmacoes[0].evidencias[0], trecho }],
      }],
    }],
  })
  const literal = '  Trecho\ncom espaços \t '
  const { service } = setup({ current: [withEvidence(literal)] })
  const result = await service.get(conflictId)
  assert.equal(result.questoes[0].confirmacoes[0].evidencias[0].trecho, literal)
  for (const trecho of ['', ' \t\n ']) {
    const invalid = setup({ current: [withEvidence(trecho)] })
    await assert.rejects(invalid.service.get(conflictId), { name: 'ZodError' })
  }
})

test('resumo rejeita dados detalhados e detalhe preserva validação de escopo e token', async () => {
  const incorrectSummary = setup({ summaries: [conflict] })
  await assert.rejects(incorrectSummary.service.list(), { name: 'ZodError' })
  const missingScope = setup({ current: [localSummary] })
  await assert.rejects(missingScope.service.get(conflictId), { name: 'ZodError' })
  const missingHistory = setup({
    current: [{ ...conflict, estado: 'resolved', token_revisao: revisionId }],
  })
  await assert.rejects(missingHistory.service.get(conflictId), { name: 'ZodError' })
})

test('consulta documental usa o predecessor persistido da revisão', () => {
  const migration = readFileSync(join(
    process.cwd(), 'supabase', 'migrations', '20261222109001_banca_dna_consulta_revisao_conflitos.sql',
  ), 'utf8')
  assert.match(migration, /'resolucao_anterior_id'\s*,\s*r\.resolucao_anterior_id\b/)
})

test('revisão classifica exatamente todas as confirmações por questão e envia token histórico', async () => {
  const { calls, service } = setup()
  const revision = await service.review({
    conflito_id: conflictId,
    token_revisao: null,
    decisoes: [{ numero: 1, aceitas: [confirmationA], rejeitadas: [confirmationB] }],
    justificativa: 'Revisão humana das duas fontes',
    evidencia: 'Trechos confrontados nas páginas indicadas',
  })
  assert.equal(revision, revisionId)
  assert.deepEqual(calls[0], ['get', conflictId])
  assert.deepEqual(calls[1], ['review', {
    conflito_id: conflictId,
    token_revisao: null,
    decisoes: [{ numero: 1, aceitas: [confirmationA], rejeitadas: [confirmationB] }],
    justificativa: 'Revisão humana das duas fontes',
    evidencia: 'Trechos confrontados nas páginas indicadas',
  }])
})

test('rejeita lista incompleta, duplicada, sem aceitas e token obsoleto antes de gravar', async () => {
  const { calls, service } = setup()
  const base = {
    conflito_id: conflictId,
    token_revisao: null,
    justificativa: 'Revisão',
    evidencia: 'Evidência',
  }
  await assert.rejects(service.review({
    ...base, decisoes: [{ numero: 1, aceitas: [confirmationA], rejeitadas: [] }],
  }), { kind: 'stale' })
  await assert.rejects(service.review({
    ...base, decisoes: [{ numero: 1, aceitas: [], rejeitadas: [confirmationA, confirmationB] }],
  }), { kind: 'invalid' })
  await assert.rejects(service.review({
    ...base, decisoes: [{ numero: 1, aceitas: [confirmationA, confirmationA], rejeitadas: [confirmationB] }],
  }), { kind: 'invalid' })

  const changed = {
    ...conflict,
    token_revisao: revisionId,
    revisoes: [{
      id: revisionId, versao: 1, anterior_id: null, resolucao_anterior_id: null, decidido_por: admin,
      criado_em: '2026-12-22T12:01:00Z', justificativa: 'anterior', evidencia: 'fonte',
      questoes: [{ numero: 1, aceitas: [confirmationA], rejeitadas: [confirmationB] }],
    }],
  }
  const staleSetup = setup({ current: [changed] })
  await assert.rejects(staleSetup.service.review({
    ...base, decisoes: [{ numero: 1, aceitas: [confirmationA], rejeitadas: [confirmationB] }],
  }), { kind: 'stale' })
  const changedCandidates = {
    ...conflict,
    questoes: [{
      ...conflict.questoes[0],
      confirmacoes: [conflict.questoes[0].confirmacoes[0]],
    }],
  }
  const changedSetup = setup({ current: [changedCandidates] })
  await assert.rejects(changedSetup.service.review({
    ...base, decisoes: [{ numero: 1, aceitas: [confirmationA], rejeitadas: [confirmationB] }],
  }), { kind: 'stale' })
  assert.equal(calls.filter(([kind]) => kind === 'review').length, 0)
})

test('global requires a classification for every question; authorization precedes repository access', async () => {
  const globalConflict = {
    ...conflict,
    numero: null,
    questoes: [conflict.questoes[0], {
      ...conflict.questoes[0],
      numero: 2,
      confirmacoes: conflict.questoes[0].confirmacoes.map((confirmation) => ({
        ...confirmation,
        id: confirmation.id === confirmationA ? '88888888-8888-4888-8888-888888888888' : '99999999-9999-4999-8999-999999999999',
      })),
    }],
  }
  const globalSetup = setup({ current: [globalConflict] })
  await assert.rejects(globalSetup.service.review({
    conflito_id: conflictId,
    token_revisao: null,
    decisoes: [{ numero: 1, aceitas: [confirmationA], rejeitadas: [confirmationB] }],
    justificativa: 'Revisão global',
    evidencia: 'Evidência global',
  }), { kind: 'stale' })

  const denied = setup({ authorize: async () => { throw new Error('FORBIDDEN') } })
  await assert.rejects(denied.service.list(), /FORBIDDEN/)
  await assert.rejects(denied.service.get(conflictId), /FORBIDDEN/)
  assert.deepEqual(denied.calls, [])
})
