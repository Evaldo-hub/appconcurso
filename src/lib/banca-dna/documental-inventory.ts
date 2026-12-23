import { z } from 'zod'

const text = (max: number) => z.string().trim().min(1).max(max)
const literalText = (max: number) => z.string().min(1).max(max).refine((value) => /\S/u.test(value))
const page = z.number().int().min(1).max(1000)
const uuid = z.string().uuid()
const numbers = z.array(z.number().int().min(1).max(1000000)).min(1).max(10000)
  .refine((value) => new Set(value).size === value.length, 'Números duplicados.')
const sha256 = z.string().regex(/^[a-f0-9]{64}$/)
const excludedContent = z.object({
  tipo: text(100), descricao: text(1000), pagina_inicial: page, pagina_final: page,
}).strict()

export const documentalEvidenceFragmentSchema = z.object({
  numero: z.number().int().positive().max(1000000),
  parte: z.enum([
    'enunciado', 'alternativa_A', 'alternativa_B', 'alternativa_C',
    'alternativa_D', 'alternativa_E', 'contexto',
  ]),
  fragmento: z.number().int().positive().max(10000),
  pagina_pdf: page,
  pagina_impressa: text(50).optional(),
  trecho: literalText(4000),
}).strict()

export const documentalDocumentVersionSchema = z.object({
  documento_id: uuid,
  prova_id: uuid,
  tipo: z.enum(['prova', 'gabarito']),
  nome_original: text(255),
  caminho_privado: text(1000),
  documento_sha256: sha256,
  tamanho_bytes: z.number().int().min(8).max(20 * 1024 * 1024),
}).strict().superRefine((value, ctx) => {
  const expectedPath = `${value.prova_id}/versions/${value.documento_id}/${value.tipo}.pdf`
  if (value.caminho_privado !== expectedPath) {
    ctx.addIssue({ code: z.ZodIssueCode.custom, path: ['caminho_privado'], message: 'Caminho de versão inválido.' })
  }
})

export const documentalInventorySchema = z.object({
  documento_id: uuid, documento_sha256: sha256,
  identificacao: text(1000), fonte_url: z.string().url().max(2000).refine((value) => value.startsWith('https://')),
  total_paginas: page, quantidade_declarada: z.number().int().min(1).max(10000),
  numeros: numbers, evidencia_pagina: page, evidencia: text(4000), versao_regra: text(100),
  exclusoes: z.array(excludedContent).max(100),
}).strict().superRefine((value, ctx) => {
  if (value.numeros.length !== value.quantidade_declarada) {
    ctx.addIssue({ code: z.ZodIssueCode.custom, path: ['numeros'], message: 'Inventário não corresponde à quantidade declarada.' })
  }
  if (value.evidencia_pagina > value.total_paginas || value.exclusoes.some((item) =>
    item.pagina_inicial > item.pagina_final || item.pagina_final > value.total_paginas)) {
    ctx.addIssue({ code: z.ZodIssueCode.custom, message: 'Página fora do documento.' })
  }
})

export const documentalConfirmationSchema = z.object({
  inventario_id: uuid, documento_sha256: sha256,
  modalidade: z.enum(['documento', 'paginas', 'questao']), numeros: numbers,
  pagina_inicial: page, pagina_final: page, evidencia_pagina: page,
  evidencia: text(4000), formato: z.enum(['multipla_escolha_ae', 'outro', 'desconhecido']),
  versao_regra: text(100),
  evidencias: z.array(documentalEvidenceFragmentSchema).min(1).max(60000),
}).strict().superRefine((value, ctx) => {
  if (value.pagina_inicial > value.pagina_final
      || value.evidencia_pagina < value.pagina_inicial
      || value.evidencia_pagina > value.pagina_final
      || (value.modalidade === 'questao' && value.numeros.length !== 1)) {
    ctx.addIssue({ code: z.ZodIssueCode.custom, message: 'Escopo de confirmação inválido.' })
  }

  const requiredParts = value.formato === 'multipla_escolha_ae'
    ? ['enunciado', 'alternativa_A', 'alternativa_B', 'alternativa_C', 'alternativa_D', 'alternativa_E']
    : ['enunciado', 'contexto']
  const questionNumbers = new Set(value.numeros)
  const partsByQuestion = new Map<number, Set<string>>()
  const fragmentGroups = new Map<string, number[]>()
  for (const fragment of value.evidencias) {
    const parts = partsByQuestion.get(fragment.numero) ?? new Set<string>()
    parts.add(fragment.parte)
    partsByQuestion.set(fragment.numero, parts)

    const key = `${fragment.numero}:${fragment.parte}`
    const fragments = fragmentGroups.get(key) ?? []
    fragments.push(fragment.fragmento)
    fragmentGroups.set(key, fragments)

    if (!questionNumbers.has(fragment.numero)
        || fragment.pagina_pdf < value.pagina_inicial
        || fragment.pagina_pdf > value.pagina_final) {
      ctx.addIssue({ code: z.ZodIssueCode.custom, path: ['evidencias'], message: 'Fragmento fora do escopo confirmado.' })
    }
  }
  for (const numero of value.numeros) {
    for (const parte of requiredParts) {
      if (!partsByQuestion.get(numero)?.has(parte)) {
        ctx.addIssue({
          code: z.ZodIssueCode.custom,
          path: ['evidencias'],
          message: `Falta evidência de ${parte} para a questão ${numero}.`,
        })
      }
    }
  }
  for (const fragments of fragmentGroups.values()) {
    const ordered = [...fragments].sort((a, b) => a - b)
    if (ordered.some((fragment, index) => fragment !== index + 1)) {
      ctx.addIssue({
        code: z.ZodIssueCode.custom,
        path: ['evidencias'],
        message: 'A sequência de fragmentos deve começar em 1 e não pode ter lacunas ou duplicatas.',
      })
      break
    }
  }
})

const documentActivationSchema = z.object({ documento_id: uuid }).strict()
const revocationSchema = z.object({ confirmacao_id: uuid, justificativa: text(2000) }).strict()
const documentRevocationSchema = z.object({ documento_id: uuid, justificativa: text(2000) }).strict()
export const documentRevocationResultSchema = z.object({
  status: z.enum(['revogado', 'ja_revogado']),
  documento_id: uuid,
  justificativa: z.string(),
  revogado_por: uuid,
  revogado_em: z.string(),
}).strict()
export type DocumentRevocationResult = z.infer<typeof documentRevocationResultSchema>
const conflictSchema = z.object({
  inventario_id: uuid,
  numero: z.number().int().positive().nullable(),
  confirmacao_id: uuid.nullable(),
  tipo: text(100),
  descricao: text(2000),
}).strict()
const conflictResolutionSchema = z.object({
  conflito_id: uuid,
  aceitas: z.array(uuid).min(1).max(1000),
  rejeitadas: z.array(uuid).max(1000),
  justificativa: text(2000),
  evidencia: text(4000),
}).strict().refine((value) => {
  const all = [...value.aceitas, ...value.rejeitadas]
  return new Set(all.map((id) => id.toLowerCase())).size === all.length
}, 'Confirmações duplicadas.')
const multipageAttestationSchema = z.object({
  confirmacao_id: uuid,
  completude_atestada: z.literal(true),
  justificativa: text(2000),
}).strict()
const attestationProofsSchema = z.array(uuid).min(1).max(50).refine(
  (proofIds) => new Set(proofIds.map((proofId) => proofId.toLowerCase())).size === proofIds.length,
  'Provas duplicadas.',
)
const multipageAttestationCandidateSchema = z.object({
  confirmacao_id: uuid,
  prova_id: uuid,
  inventario_id: uuid,
  documento_sha256: sha256,
  modalidade: z.enum(['documento', 'paginas', 'questao']),
  pagina_inicial: page,
  pagina_final: page,
  formato: z.enum(['multipla_escolha_ae', 'outro', 'desconhecido']),
  versao_regra: text(100),
  numeros: z.array(z.number().int().positive().max(1000000)).min(1),
  evidencias: z.array(documentalEvidenceFragmentSchema.extend({
    pagina_impressa: z.string().nullable(),
  })).min(1),
}).strict().superRefine((value, ctx) => {
  if (value.pagina_inicial > value.pagina_final) {
    ctx.addIssue({ code: z.ZodIssueCode.custom, path: ['pagina_final'], message: 'Intervalo de páginas inválido.' })
  }
  const numbers = new Set(value.numeros)
  if (numbers.size !== value.numeros.length || value.evidencias.some((evidence) =>
    !numbers.has(evidence.numero) || evidence.pagina_pdf < value.pagina_inicial
      || evidence.pagina_pdf > value.pagina_final)) {
    ctx.addIssue({ code: z.ZodIssueCode.custom, path: ['evidencias'], message: 'Evidência fora do escopo.' })
  }
  if (value.pagina_inicial === value.pagina_final
      && new Set(value.evidencias.map((evidence) => evidence.pagina_pdf)).size < 2) {
    ctx.addIssue({ code: z.ZodIssueCode.custom, path: ['evidencias'], message: 'Confirmação não é multipágina.' })
  }
})
const coverageSchema = z.object({
  rows: z.array(z.object({
    numero: z.number().int().positive(),
    estado: z.enum(['coberta', 'sem_cobertura', 'conflitante', 'documento_divergente', 'review_required']),
  }).strict()),
  complete: z.boolean(),
}).strict()
const inventorySummarySchema = z.object({
  id: uuid,
  prova_id: uuid,
  documento_id: uuid,
  documento_sha256: sha256,
  documento_versao: z.number().int().positive(),
  estado: z.enum(['active', 'review_required', 'superseded']),
  total_paginas: page,
  quantidade_declarada: z.number().int().positive(),
  versao_regra: text(100),
  confirmado_por: uuid,
  confirmado_em: z.string().min(1),
}).strict()
const auditEventSchema = z.object({
  id: z.number().int().positive(),
  evento: z.enum([
    'inventario_criado', 'inventario_substituido', 'confirmacao_criada',
    'confirmacao_revogada', 'revisao_exigida', 'documento_versao_criada',
    'documento_versao_ativada', 'documento_versao_revogada',
    'conflito_registrado', 'conflito_resolvido',
    'inventario_vinculado_tarefa', 'confirmacao_atestada_multipagina',
  ]),
  confirmacao_id: uuid.nullable(),
  documento_id: uuid.nullable(),
  administrador_id: uuid,
  justificativa: z.string().nullable(),
  detalhes: z.record(z.unknown()),
  criado_em: z.string().min(1),
}).strict()

export type DocumentalInventory = z.infer<typeof documentalInventorySchema>
export type DocumentalConfirmation = z.infer<typeof documentalConfirmationSchema>
export type DocumentalEvidenceFragment = z.infer<typeof documentalEvidenceFragmentSchema>
export type DocumentalDocumentVersion = z.infer<typeof documentalDocumentVersionSchema>
export type DocumentalCoverage = z.infer<typeof coverageSchema>
export type DocumentalInventorySummary = z.infer<typeof inventorySummarySchema>
export type DocumentalAuditEvent = z.infer<typeof auditEventSchema>

export interface DocumentalInventoryRepository {
  registerDocumentVersion(value: DocumentalDocumentVersion): Promise<number>
  activateDocumentVersion(documentId: string): Promise<number>
  registerInventory(value: DocumentalInventory): Promise<string>
  confirmFormat(value: DocumentalConfirmation): Promise<string>
  revokeConfirmation(confirmationId: string, reason: string): Promise<void>
  revokeDocumentVersion(documentId: string, reason: string): Promise<unknown>
  generateDecisionManifest(inventoryId: string): Promise<unknown>
  registerConflict(value: z.infer<typeof conflictSchema>): Promise<string>
  resolveConflict(value: z.infer<typeof conflictResolutionSchema>): Promise<string>
  attestMultipage(value: z.infer<typeof multipageAttestationSchema>): Promise<void>
  listMultipageAttestations(proofIds: string[]): Promise<unknown>
  coverage(inventoryId: string): Promise<unknown>
  listInventories(provaId?: string): Promise<unknown>
  audit(inventoryId: string): Promise<unknown>
  auditDocument(provaId: string, documentId?: string): Promise<unknown>
}

export function createDocumentalInventoryService(deps: {
  authorize(): Promise<{ id: string }>
  repository(): DocumentalInventoryRepository
}) {
  return {
    async registerDocumentVersion(raw: unknown) {
      await deps.authorize()
      const value = documentalDocumentVersionSchema.parse(raw)
      return z.number().int().positive().parse(
        await deps.repository().registerDocumentVersion(value),
      )
    },
    async activateDocumentVersion(raw: unknown) {
      await deps.authorize()
      const value = documentActivationSchema.parse(raw)
      return z.number().int().positive().parse(
        await deps.repository().activateDocumentVersion(value.documento_id),
      )
    },
    async registerInventory(raw: unknown) {
      await deps.authorize()
      const value = documentalInventorySchema.parse(raw)
      return uuid.parse(await deps.repository().registerInventory(value))
    },
    async confirmFormat(raw: unknown) {
      await deps.authorize()
      const value = documentalConfirmationSchema.parse(raw)
      return uuid.parse(await deps.repository().confirmFormat(value))
    },
    async revokeConfirmation(raw: unknown) {
      await deps.authorize()
      const value = revocationSchema.parse(raw)
      await deps.repository().revokeConfirmation(value.confirmacao_id, value.justificativa)
    },
    async revokeDocumentVersion(raw: unknown) {
      await deps.authorize()
      const value = documentRevocationSchema.parse(raw)
      return documentRevocationResultSchema.parse(
        await deps.repository().revokeDocumentVersion(value.documento_id, value.justificativa),
      )
    },
    async generateDecisionManifest(raw: unknown) {
      await deps.authorize()
      const inventoryId = uuid.parse(raw)
      return deps.repository().generateDecisionManifest(inventoryId)
    },
    async registerConflict(raw: unknown) {
      await deps.authorize()
      const value = conflictSchema.parse(raw)
      return uuid.parse(await deps.repository().registerConflict(value))
    },
    async resolveConflict(raw: unknown) {
      await deps.authorize()
      const value = conflictResolutionSchema.parse(raw)
      return uuid.parse(await deps.repository().resolveConflict(value))
    },
    async attestMultipage(raw: unknown) {
      await deps.authorize()
      const value = multipageAttestationSchema.parse(raw)
      await deps.repository().attestMultipage(value)
    },
    async listMultipageAttestations(rawProofIds: unknown) {
      await deps.authorize()
      const proofIds = attestationProofsSchema.parse(rawProofIds)
      return z.array(multipageAttestationCandidateSchema).parse(
        await deps.repository().listMultipageAttestations(proofIds),
      )
    },
    async coverage(raw: unknown): Promise<DocumentalCoverage> {
      await deps.authorize()
      const inventoryId = uuid.parse(raw)
      return coverageSchema.parse(await deps.repository().coverage(inventoryId))
    },
    async listInventories(provaId?: unknown): Promise<DocumentalInventorySummary[]> {
      await deps.authorize()
      const id = provaId === undefined ? undefined : uuid.parse(provaId)
      return z.array(inventorySummarySchema).parse(await deps.repository().listInventories(id))
    },
    async audit(raw: unknown): Promise<DocumentalAuditEvent[]> {
      await deps.authorize()
      const inventoryId = uuid.parse(raw)
      return z.array(auditEventSchema).parse(await deps.repository().audit(inventoryId))
    },
    async auditDocument(raw: unknown): Promise<DocumentalAuditEvent[]> {
      await deps.authorize()
      const value = z.object({ prova_id: uuid, documento_id: uuid.optional() }).strict().parse(raw)
      return z.array(auditEventSchema).parse(
        await deps.repository().auditDocument(value.prova_id, value.documento_id),
      )
    },
  }
}
