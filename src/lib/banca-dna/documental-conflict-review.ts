import { z } from 'zod'

const uuid = z.string().uuid().transform((value) => value.toLowerCase())
const text = (max: number) => z.string().trim().min(1).max(max)
const page = z.number().int().min(1).max(1000)
const evidenceSchema = z.object({
  parte: z.enum([
    'enunciado', 'alternativa_A', 'alternativa_B', 'alternativa_C',
    'alternativa_D', 'alternativa_E', 'contexto',
  ]),
  fragmento: z.number().int().positive().max(10000),
  pagina_pdf: page,
  pagina_impressa: z.string().nullable(),
  trecho: z.string().min(1).max(4000).refine((value) => /\S/u.test(value)),
}).strict()
const confirmationSchema = z.object({
  id: uuid,
  modalidade: z.enum(['documento', 'paginas', 'questao']),
  pagina_inicial: page,
  pagina_final: page,
  formato: z.enum(['multipla_escolha_ae', 'outro', 'desconhecido']),
  versao_regra: text(100),
  documento_sha256: z.string().regex(/^[a-f0-9]{64}$/),
  multipagina_atestada: z.boolean(),
  evidencias: z.array(evidenceSchema),
}).strict()
const decisionSetSchema = z.object({
  aceitas: z.array(uuid).max(1000),
  rejeitadas: z.array(uuid).max(1000),
}).strict()
const questionSchema = z.object({
  numero: z.number().int().positive().max(1000000),
  confirmacoes: z.array(confirmationSchema),
  integridade: decisionSetSchema.nullable(),
  ultima_revisao: decisionSetSchema.nullable(),
}).strict()
const revisionQuestionSchema = z.object({
  numero: z.number().int().positive().max(1000000),
  aceitas: z.array(uuid).max(1000),
  rejeitadas: z.array(uuid).max(1000),
}).strict()
const revisionSchema = z.object({
  id: uuid,
  versao: z.number().int().positive(),
  anterior_id: uuid.nullable(),
  resolucao_anterior_id: uuid.nullable(),
  decidido_por: uuid,
  criado_em: z.string().min(1),
  justificativa: text(2000),
  evidencia: text(4000),
  questoes: z.array(revisionQuestionSchema),
}).strict()
const historicalResolutionSchema = z.object({
  id: uuid,
  decisao: text(100),
  justificativa: text(2000),
  evidencia: z.string().nullable(),
  resolvido_por: uuid,
  resolvido_em: z.string().min(1),
}).strict()
const conflictBaseSchema = z.object({
  conflito_id: uuid,
  prova_id: uuid,
  inventario_id: uuid,
  numero: z.number().int().positive().max(1000000).nullable(),
  tipo: text(100),
  descricao: text(2000),
  estado: z.enum(['open', 'resolved']),
  criado_em: z.string().min(1),
  token_revisao: uuid.nullable(),
}).strict()
const conflictSummarySchema = conflictBaseSchema.extend({
  resolucao_historica: z.null(),
  revisoes: z.array(z.never()).max(0),
  questoes: z.array(z.never()).max(0),
}).strict()
const conflictSchema = conflictBaseSchema.extend({
  resolucao_historica: historicalResolutionSchema.nullable(),
  revisoes: z.array(revisionSchema),
  questoes: z.array(questionSchema),
}).strict().superRefine((conflict, ctx) => {
  const questionNumbers = conflict.questoes.map((question) => question.numero)
  if (new Set(questionNumbers).size !== questionNumbers.length
      || (conflict.numero !== null && (questionNumbers.length !== 1 || questionNumbers[0] !== conflict.numero))) {
    ctx.addIssue({ code: z.ZodIssueCode.custom, path: ['questoes'], message: 'Escopo de questões inconsistente.' })
  }
  for (const question of conflict.questoes) {
    const confirmationIds = question.confirmacoes.map((confirmation) => confirmation.id.toLowerCase())
    if (new Set(confirmationIds).size !== confirmationIds.length) {
      ctx.addIssue({ code: z.ZodIssueCode.custom, path: ['questoes'], message: 'Confirmações duplicadas.' })
    }
  }
  const latest = conflict.revisoes.at(-1)
  if (conflict.token_revisao !== (latest?.id ?? conflict.resolucao_historica?.id ?? null)) {
    ctx.addIssue({ code: z.ZodIssueCode.custom, path: ['token_revisao'], message: 'Token não corresponde ao histórico.' })
  }
})

const reviewSchema = z.object({
  conflito_id: uuid,
  token_revisao: uuid.nullable(),
  decisoes: z.array(z.object({
    numero: z.number().int().positive().max(1000000),
    aceitas: z.array(uuid).max(1000),
    rejeitadas: z.array(uuid).max(1000),
  }).strict()).min(1).max(10000),
  justificativa: text(2000),
  evidencia: text(4000),
}).strict()

export type DocumentalConflictReview = z.infer<typeof conflictSchema>
export type DocumentalConflictReviewRepository = {
  listConflictReviews(offset: number): Promise<unknown>
  getConflictReview(conflictId: string): Promise<unknown>
  reviewConflict(value: {
    conflito_id: string
    token_revisao: string | null
    decisoes: z.infer<typeof reviewSchema>['decisoes']
    justificativa: string
    evidencia: string
  }): Promise<string>
}

export class DocumentalConflictReviewError extends Error {
  constructor(readonly kind: 'stale' | 'not-found' | 'invalid', options?: ErrorOptions) {
    super(kind === 'stale' ? 'CONFLICT_REVIEW_STALE' : `CONFLICT_REVIEW_${kind.toUpperCase()}`, options)
    this.name = 'DocumentalConflictReviewError'
  }
}

function sortedIds(ids: string[]) {
  return ids.map((id) => id.toLowerCase()).sort()
}

function validateReviewAgainstConflict(
  input: z.infer<typeof reviewSchema>,
  conflict: DocumentalConflictReview,
) {
  if (conflict.token_revisao !== input.token_revisao) throw new DocumentalConflictReviewError('stale')
  const decisions = new Map<number, typeof input.decisoes[number]>()
  for (const decision of input.decisoes) {
    if (decisions.has(decision.numero)) throw new DocumentalConflictReviewError('invalid')
    decisions.set(decision.numero, decision)
  }
  if (decisions.size !== conflict.questoes.length
      || conflict.questoes.some((question) => !decisions.has(question.numero))) {
    throw new DocumentalConflictReviewError('stale')
  }
  for (const question of conflict.questoes) {
    const decision = decisions.get(question.numero)
    if (!decision || decision.aceitas.length === 0) throw new DocumentalConflictReviewError('invalid')
    const submitted = [...decision.aceitas, ...decision.rejeitadas]
    const candidateIds = question.confirmacoes.map((confirmation) => confirmation.id)
    if (new Set(submitted.map((id) => id.toLowerCase())).size !== submitted.length) {
      throw new DocumentalConflictReviewError('invalid')
    }
    if (JSON.stringify(sortedIds(submitted)) !== JSON.stringify(sortedIds(candidateIds))) {
      throw new DocumentalConflictReviewError('stale')
    }
  }
  return [...decisions.values()].sort((a, b) => a.numero - b.numero)
}

export function createDocumentalConflictReviewService(deps: {
  authorize(): Promise<{ id: string }>
  repository(): DocumentalConflictReviewRepository
}) {
  async function getAuthorizedConflict(rawConflictId: unknown) {
    await deps.authorize()
    const conflictId = uuid.parse(rawConflictId)
    const rows = z.array(conflictSchema).parse(await deps.repository().getConflictReview(conflictId))
    if (rows.length !== 1 || rows[0]?.conflito_id !== conflictId) {
      throw new DocumentalConflictReviewError('not-found')
    }
    return rows[0]
  }

  return {
    async list(rawPage: unknown = 1) {
      await deps.authorize()
      const currentPage = z.number().int().min(1).max(20001).parse(rawPage)
      const offset = (currentPage - 1) * 50
      return z.array(conflictSummarySchema).parse(await deps.repository().listConflictReviews(offset))
    },
    get: getAuthorizedConflict,
    async review(raw: unknown) {
      await deps.authorize()
      const input = reviewSchema.parse(raw)
      const rows = z.array(conflictSchema).parse(await deps.repository().getConflictReview(input.conflito_id))
      if (rows.length !== 1 || rows[0]?.conflito_id !== input.conflito_id) {
        throw new DocumentalConflictReviewError('not-found')
      }
      const conflict = rows[0]
      const decisions = validateReviewAgainstConflict(input, conflict)

      try {
        return uuid.parse(await deps.repository().reviewConflict({
          ...input,
          decisoes: decisions,
        }))
      } catch (error) {
        const code = error && typeof error === 'object' && 'code' in error
          ? error.code
          : error && typeof error === 'object' && 'cause' in error
            && error.cause && typeof error.cause === 'object' && 'code' in error.cause
            ? error.cause.code
            : undefined
        if (code === '40001') throw new DocumentalConflictReviewError('stale', { cause: error })
        try {
          const currentRows = z.array(conflictSchema).parse(
            await deps.repository().getConflictReview(input.conflito_id),
          )
          if (currentRows.length === 1 && currentRows[0]?.conflito_id === input.conflito_id) {
            try {
              validateReviewAgainstConflict(input, currentRows[0])
            } catch (snapshotError) {
              if (snapshotError instanceof DocumentalConflictReviewError
                  && snapshotError.kind === 'stale') {
                throw snapshotError
              }
            }
          }
        } catch (snapshotError) {
          if (snapshotError instanceof DocumentalConflictReviewError
              && snapshotError.kind === 'stale') throw snapshotError
        }
        throw error
      }
    },
  }
}
