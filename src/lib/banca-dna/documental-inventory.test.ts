import assert from 'node:assert/strict'
import test from 'node:test'
import {
  createDocumentalInventoryService,
  documentalConfirmationSchema,
  documentalInventorySchema,
  type DocumentalInventoryRepository,
  type DocumentRevocationResult,
} from './documental-inventory'

const admin = '11111111-1111-4111-8111-111111111111'
const id = '22222222-2222-4222-8222-222222222222'
const proofId = '33333333-3333-4333-8333-333333333333'
const documentRevocation: DocumentRevocationResult = {
  status: 'revogado', documento_id: id, justificativa: 'Versão incorreta', revogado_por: admin, revogado_em: '2026-12-22T10:00:00Z',
}
const inventory = {
  documento_id: id, documento_sha256: 'a'.repeat(64), identificacao: 'Caderno teste',
  fonte_url: 'https://example.test/prova.pdf', total_paginas: 20, quantidade_declarada: 1,
  numeros: [1], evidencia_pagina: 1, evidencia: 'Inventário declarado', versao_regra: 'v1',
  exclusoes: [{ tipo: 'discursiva', descricao: 'Redação fora do escopo objetivo', pagina_inicial: 17, pagina_final: 17 }],
}
const evidenceParts = [
  'enunciado', 'alternativa_A', 'alternativa_B', 'alternativa_C', 'alternativa_D', 'alternativa_E',
] as const
const evidence = evidenceParts.map((parte, index) => ({
  numero: 1, parte, fragmento: 1, pagina_pdf: index === 0 ? 3 : 4, trecho: ` Trecho ${parte} `,
}))
const confirmation = {
  inventario_id: id, documento_sha256: 'a'.repeat(64), modalidade: 'documento',
  numeros: [1], pagina_inicial: 3, pagina_final: 16, evidencia_pagina: 3,
  evidencia: 'Cinco opções', formato: 'multipla_escolha_ae', versao_regra: 'v1',
  evidencias: evidence,
}
const summary = {
  id, prova_id: proofId, documento_id: id, documento_sha256: 'a'.repeat(64),
  documento_versao: 1, estado: 'active', total_paginas: 20, quantidade_declarada: 1,
  versao_regra: 'v1', confirmado_por: admin, confirmado_em: '2026-01-01T00:00:00Z',
}
const coverage = { rows: [{ numero: 1, estado: 'sem_cobertura' }], complete: false }
const attestationCandidate = {
  confirmacao_id: '44444444-4444-4444-8444-444444444444',
  prova_id: proofId,
  inventario_id: id,
  documento_sha256: 'a'.repeat(64),
  modalidade: 'questao',
  pagina_inicial: 3,
  pagina_final: 4,
  formato: 'multipla_escolha_ae',
  versao_regra: 'v1',
  numeros: [1],
  evidencias: evidence.map((fragment) => ({ ...fragment, pagina_impressa: null })),
}

function setup(
  authorize = async () => ({ id: admin }),
  coverageResult: unknown = coverage,
  auditResult: unknown = [],
  attestationCandidates: unknown = [attestationCandidate],
) {
  const calls: unknown[][] = []
  const repository: DocumentalInventoryRepository = {
    async registerDocumentVersion(value) { calls.push(['registerVersion', value]); return 2 },
    async activateDocumentVersion(documentId) { calls.push(['activate', documentId]); return 2 },
    async registerInventory(value) { calls.push(['inventory', value]); return id },
    async confirmFormat(value) { calls.push(['confirmation', value]); return id },
    async revokeConfirmation(...args) { calls.push(['revoke', ...args]) },
    async revokeDocumentVersion(...args) { calls.push(['revokeDocument', ...args]); return documentRevocation },
    async generateDecisionManifest(inventoryId) { calls.push(['manifest', inventoryId]); return { status: 'gerado' } },
    async registerConflict(value) { calls.push(['conflict', value]); return id },
    async resolveConflict(value) { calls.push(['resolve', value]); return id },
    async attestMultipage(value) { calls.push(['attest', value]) },
    async listMultipageAttestations(proofIds) { calls.push(['attestationCandidates', proofIds]); return attestationCandidates },
    async coverage() { calls.push(['coverage']); return coverageResult },
    async listInventories(provaId) { calls.push(['inventories', provaId]); return [summary] },
    async audit() { calls.push(['audit']); return [] },
    async auditDocument(provaId, documentId) { calls.push(['auditDocument', provaId, documentId]); return auditResult },
  }
  return { calls, service: createDocumentalInventoryService({ authorize, repository: () => repository }) }
}

test('inventário explícito aceita exclusão discursiva e rejeita lacuna na quantidade e duplicatas', () => {
  assert.equal(documentalInventorySchema.parse(inventory).exclusoes[0].tipo, 'discursiva')
  assert.throws(() => documentalInventorySchema.parse({ ...inventory, numeros: [] }))
  assert.throws(() => documentalInventorySchema.parse({ ...inventory, quantidade_declarada: 2 }))
  assert.throws(() => documentalInventorySchema.parse({ ...inventory, numeros: [1, 1], quantidade_declarada: 2 }))
  assert.throws(() => documentalInventorySchema.parse({ ...inventory, evidencia_pagina: 21 }))
})

test('confirmação exige evidência por enunciado e alternativas e aceita questão entre páginas', () => {
  const parsed = documentalConfirmationSchema.parse(confirmation)
  assert.equal(parsed.evidencias.length, 6)
  assert.equal(parsed.evidencias[0].trecho, ' Trecho enunciado ')
  const spanningQuestion = {
    ...confirmation,
    evidencias: evidence.map((fragment, index) => ({ ...fragment, pagina_pdf: index < 3 ? 3 : 4 })),
  }
  assert.equal(documentalConfirmationSchema.parse(spanningQuestion).evidencias[5].pagina_pdf, 4)
  assert.throws(() => documentalConfirmationSchema.parse({
    ...confirmation,
    evidencias: evidence.filter((fragment) => fragment.parte !== 'alternativa_E'),
  }))
  assert.throws(() => documentalConfirmationSchema.parse({
    ...confirmation,
    modalidade: 'questao',
    numeros: [1, 2],
  }))
  assert.throws(() => documentalConfirmationSchema.parse({
    ...confirmation,
    evidencia_pagina: 2,
  }))
  assert.throws(() => documentalConfirmationSchema.parse({
    ...confirmation,
    evidencias: evidence.map((fragment) =>
      fragment.parte === 'enunciado' ? { ...fragment, fragmento: 2 } : fragment),
  }))
  assert.throws(() => documentalConfirmationSchema.parse({
    ...confirmation,
    confirmado_por: admin,
  }))
})

test('serviço valida e delega operações sem enviar identidade administrativa ao repositório', async () => {
  const { calls, service } = setup()
  await service.registerDocumentVersion({
    documento_id: id, prova_id: proofId, tipo: 'prova', nome_original: 'prova-v2.pdf',
    caminho_privado: `${proofId}/versions/${id}/prova.pdf`, documento_sha256: 'a'.repeat(64), tamanho_bytes: 100,
  })
  await service.activateDocumentVersion({ documento_id: id })
  await service.registerInventory(inventory)
  await service.confirmFormat(confirmation)
  await service.revokeConfirmation({ confirmacao_id: id, justificativa: '  Revisão  ' })
  await service.registerConflict({
    inventario_id: id, numero: 1, confirmacao_id: id, tipo: 'divergencia', descricao: 'Revisar evidência',
  })
  await service.resolveConflict({
    conflito_id: id, aceitas: [id], rejeitadas: [], justificativa: 'Conferido', evidencia: 'Trecho conferido',
  })
  assert.deepEqual(await service.listMultipageAttestations([proofId]), [attestationCandidate])
  assert.equal(calls[0]?.[0], 'registerVersion')
  assert.equal(calls[1]?.[0], 'activate')
  assert.deepEqual(calls[4], ['revoke', id, 'Revisão'])
  assert.equal(calls.length, 8)
  await assert.rejects(service.registerDocumentVersion({
    documento_id: id, prova_id: proofId, tipo: 'prova', nome_original: 'prova-v2.pdf',
    caminho_privado: 'unexpected/path.pdf', documento_sha256: 'a'.repeat(64), tamanho_bytes: 100,
  }))
  await assert.rejects(service.confirmFormat({ ...confirmation, confirmado_por: admin }))
  await assert.rejects(service.confirmFormat({ ...confirmation, evidencias: [] }))
  await assert.rejects(service.revokeConfirmation({ confirmacao_id: id, justificativa: ' ' }))
  await assert.rejects(service.resolveConflict({
    conflito_id: id, aceitas: [id], rejeitadas: [id], justificativa: 'Conferido', evidencia: 'Trecho conferido',
  }))
  await assert.rejects(service.resolveConflict({
    conflito_id: id, aceitas: [id], rejeitadas: [], justificativa: 'Conferido',
  }))
  await assert.rejects(service.listMultipageAttestations([]))
  await assert.rejects(service.listMultipageAttestations([proofId, proofId]))
  assert.equal(calls.length, 8)
})

test('revogação de documento valida justificativa, devolve estado idempotente e exige autorização', async () => {
  const { calls, service } = setup()
  assert.deepEqual(await service.revokeDocumentVersion({ documento_id: id, justificativa: '  Versão incorreta ' }), documentRevocation)
  assert.deepEqual(calls[0], ['revokeDocument', id, 'Versão incorreta'])
  await assert.rejects(service.revokeDocumentVersion({ documento_id: id, justificativa: ' ' }))
  await assert.rejects(service.revokeDocumentVersion({ documento_id: 'invalido', justificativa: 'Motivo' }))
  await assert.rejects(service.revokeDocumentVersion({ documento_id: id, justificativa: 'Motivo', status: 'revogado' }))
  assert.equal(calls.length, 1)
  const denied = setup(async () => { throw new Error('FORBIDDEN') })
  await assert.rejects(denied.service.revokeDocumentVersion({ documento_id: id, justificativa: 'Motivo' }), /FORBIDDEN/)
  assert.equal(denied.calls.length, 0)
})

test('geração de manifesto exige inventário válido e autorização administrativa', async () => {
  const { calls, service } = setup()
  assert.deepEqual(await service.generateDecisionManifest(id), { status: 'gerado' })
  assert.deepEqual(calls[0], ['manifest', id])
  await assert.rejects(service.generateDecisionManifest('invalido'))
  assert.equal(calls.length, 1)
  const denied = setup(async () => { throw new Error('FORBIDDEN') })
  await assert.rejects(denied.service.generateDecisionManifest(id), /FORBIDDEN/)
  assert.equal(denied.calls.length, 0)
})

test('autorização ocorre antes da validação e de qualquer acesso ao repositório', async () => {
  const { service, calls } = setup(async () => { throw new Error('FORBIDDEN') })
  await assert.rejects(service.registerInventory({}), /FORBIDDEN/)
  await assert.rejects(service.registerDocumentVersion({}), /FORBIDDEN/)
  await assert.rejects(service.confirmFormat(confirmation), /FORBIDDEN/)
  await assert.rejects(service.revokeConfirmation({}), /FORBIDDEN/)
  await assert.rejects(service.coverage('invalid'), /FORBIDDEN/)
  await assert.rejects(service.listInventories('invalid'), /FORBIDDEN/)
  await assert.rejects(service.auditDocument({}), /FORBIDDEN/)
  await assert.rejects(service.attestMultipage({}), /FORBIDDEN/)
  await assert.rejects(service.listMultipageAttestations('invalid'), /FORBIDDEN/)
  assert.equal(calls.length, 0)
})

test('consulta de atestações valida evidências e escopo multipágina retornados', async () => {
  const { calls, service } = setup()
  assert.deepEqual(await service.listMultipageAttestations([proofId]), [attestationCandidate])
  assert.deepEqual(calls, [['attestationCandidates', [proofId]]])

  const invalidCandidate = {
    ...attestationCandidate,
    pagina_inicial: 3,
    pagina_final: 3,
    evidencias: evidence.map((fragment) => ({ ...fragment, pagina_impressa: null, pagina_pdf: 3 })),
  }
  const invalidSetup = setup(async () => ({ id: admin }), coverage, [], [invalidCandidate])
  await assert.rejects(invalidSetup.service.listMultipageAttestations([proofId]))
})

test('atesta explicitamente completude multipágina com autorização e justificativa', async () => {
  const { calls, service } = setup()
  await service.attestMultipage({ confirmacao_id: id, completude_atestada: true, justificativa: ' Conferido ' })
  assert.deepEqual(calls, [['attest', {
    confirmacao_id: id, completude_atestada: true, justificativa: 'Conferido',
  }]])
  await assert.rejects(service.attestMultipage({
    confirmacao_id: id, completude_atestada: false, justificativa: 'Conferido',
  }))
  await assert.rejects(service.attestMultipage({
    confirmacao_id: id, completude_atestada: true, justificativa: ' ',
  }))
  assert.equal(calls.length, 1)
})

test('consultas validam resposta do repositório e retornam auditoria e cobertura', async () => {
  const { service, calls } = setup(async () => ({ id: admin }), { rows: [], complete: 'yes' })
  assert.equal(await service.activateDocumentVersion({ documento_id: id }), 2)
  await assert.rejects(service.coverage(id), { name: 'ZodError' })
  assert.deepEqual(await service.listInventories(proofId), [summary])
  assert.deepEqual(await service.audit(id), [])
  assert.deepEqual(calls.slice(-3), [['coverage'], ['inventories', proofId], ['audit']])
})

test('auditoria documental valida prova e documento e nao recebe identidade administrativa', async () => {
  const events = ['documento_versao_criada', 'documento_versao_revogada'].map((evento, index) => ({
    id: index + 1, evento, confirmacao_id: null, documento_id: id, administrador_id: admin,
    justificativa: null, detalhes: {}, criado_em: '2026-01-01T00:00:00Z',
  }))
  const { calls, service } = setup(async () => ({ id: admin }), coverage, events)
  assert.deepEqual(await service.auditDocument({ prova_id: proofId }), events)
  assert.deepEqual(await service.auditDocument({ prova_id: proofId, documento_id: id }), events)
  await assert.rejects(service.auditDocument({ prova_id: proofId, administrador_id: admin }))
  await assert.rejects(service.auditDocument({ prova_id: proofId, documento_id: 'invalid' }))
  assert.deepEqual(calls, [
    ['auditDocument', proofId, undefined],
    ['auditDocument', proofId, id],
  ])
})
