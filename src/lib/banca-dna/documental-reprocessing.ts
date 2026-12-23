import { z } from 'zod'

export const documentalReprocessingSchema = z.object({
  tarefa_anterior_id: z.string().uuid(),
  inventario_id: z.string().uuid(),
  justificativa: z.string().trim().min(1).max(2000),
}).strict()

export type DocumentalReprocessing = z.infer<typeof documentalReprocessingSchema>

const taskIdsSchema = z.array(z.string().uuid()).min(1).max(500)
  .refine((ids) => new Set(ids.map((id) => id.toLowerCase())).size === ids.length)
const candidateSchema = z.object({
  tarefa_id: z.string().uuid(),
  prova_id: z.string().uuid(),
  documento_id: z.string().uuid(),
  documento_versao: z.number().int().positive(),
  documento_sha256: z.string().regex(/^[a-f0-9]{64}$/),
  inventario_id: z.string().uuid(),
  inventario_estado: z.enum(['active', 'review_required', 'superseded']),
  cobertura_completa: z.boolean(),
}).strict()

export async function collectReprocessingCandidatePages(
  fetchPage: (start: number, end: number) => Promise<{ rows: unknown; count: number | null }>,
) {
  const rows: unknown[] = []
  let expectedCount: number | undefined
  for (;;) {
    const result = await fetchPage(rows.length, rows.length + 99)
    const pageRows = z.array(z.unknown()).parse(result.rows)
    const count = z.number().int().min(0).max(10000).parse(result.count)
    if (expectedCount !== undefined && expectedCount !== count) {
      throw new Error('BANCA_DNA_REPROCESSING_LIST_CHANGED')
    }
    expectedCount = count
    if (rows.length + pageRows.length > count || (pageRows.length === 0 && rows.length < count)) {
      throw new Error('BANCA_DNA_REPROCESSING_LIST_INCOMPLETE')
    }
    rows.push(...pageRows)
    if (rows.length === count) return rows
  }
}

export function createDocumentalReprocessingService(deps: {
  authorize: () => Promise<unknown>
  reprocess: (input: DocumentalReprocessing) => Promise<unknown>
  listCandidates: (taskIds: string[]) => Promise<unknown>
}) {
  return {
    async reprocess(raw: unknown) {
      await deps.authorize()
      const input = documentalReprocessingSchema.parse(raw)
      return z.string().uuid().parse(await deps.reprocess(input))
    },
    async listCandidates(raw: unknown) {
      await deps.authorize()
      const taskIds = taskIdsSchema.parse(raw)
      const candidates = z.array(candidateSchema).parse(await deps.listCandidates(taskIds))
      const requested = new Set(taskIds.map((id) => id.toLowerCase()))
      if (candidates.some((candidate) => !requested.has(candidate.tarefa_id.toLowerCase()))) {
        throw new Error('BANCA_DNA_REPROCESSING_UNEXPECTED_TASK')
      }
      const keys = candidates.map((candidate) =>
        `${candidate.tarefa_id.toLowerCase()}:${candidate.inventario_id.toLowerCase()}`)
      if (new Set(keys).size !== keys.length) throw new Error('BANCA_DNA_REPROCESSING_LIST_CHANGED')
      return candidates
    },
  }
}
