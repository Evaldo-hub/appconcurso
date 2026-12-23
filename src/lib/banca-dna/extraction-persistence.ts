import { z } from 'zod'
import { historicalExtractionSchema } from './historical-extraction'

const uuid = z.string().uuid()
const finishResultSchema = z.discriminatedUnion('status', [
  z.object({
    status: z.literal('completed'),
    taskId: uuid,
    inserted: z.number().int().nonnegative(),
    totalExtracted: z.number().int().positive(),
    duplicatesEquivalent: z.number().int().nonnegative(),
  }).strict(),
  z.object({
    status: z.literal('review_required'),
    taskId: uuid,
    totalExtracted: z.number().int().nonnegative(),
    invalid: z.number().int().nonnegative(),
    divergent: z.number().int().nonnegative(),
  }).strict(),
])
const requestSchema = z.object({
  tarefa: uuid,
  execucao: uuid,
  documento: uuid,
  sha256: z.string().regex(/^[a-f0-9]{64}$/),
  inicio: z.number().int().min(1).max(1000),
  fim: z.number().int().min(1).max(1000),
  total: z.number().int().min(1).max(1000),
  modelo: z.string().trim().min(1).max(1000),
  versao_prompt: z.literal('banca-extracao-v2'),
  resultado: historicalExtractionSchema,
}).strict().superRefine((request, context) => {
  if (request.fim < request.inicio || request.fim > request.inicio + 4 || request.total < request.fim
      || request.resultado.gabaritos.length !== 0
      || request.resultado.questoes.some((question) => question.origem.pagina < request.inicio || question.origem.pagina > request.fim)) {
    context.addIssue({ code: z.ZodIssueCode.custom, message: 'Intervalo ou resultado incompatível com o lote.' })
  }
})

export interface ExtractionPersistenceDatabase {
  rpc(name: string, args: Record<string, unknown>): PromiseLike<{ data: unknown; error: { message: string } | null }>
}

export function createExtractionPersistence(db: ExtractionPersistenceDatabase) {
  return {
    async saveBatch(raw: unknown) {
      const request = requestSchema.parse(raw)
      const { error } = await db.rpc('banca_dna_gravar_lote_prova_v2', {
        p_tarefa: request.tarefa, p_execucao: request.execucao, p_documento: request.documento,
        p_sha256: request.sha256, p_inicio: request.inicio, p_fim: request.fim, p_total: request.total,
        p_modelo: request.modelo, p_resultado: request.resultado,
      })
      if (error) throw new Error(`BANCA_DNA_BATCH_PERSISTENCE_FAILED: ${error.message}`)
    },
    async finish(raw: unknown) {
      const request = z.object({ tarefa: uuid, execucao: uuid }).strict().parse(raw)
      const { data, error } = await db.rpc('banca_dna_concluir_prova', {
        p_tarefa: request.tarefa, p_execucao: request.execucao,
      })
      if (error) throw new Error(`BANCA_DNA_FINALIZATION_FAILED: ${error.message}`)
      const result = finishResultSchema.parse(data)
      if (result.taskId !== request.tarefa) {
        throw new Error('BANCA_DNA_FINALIZATION_TASK_MISMATCH')
      }
      if (result.status === 'completed'
          && result.totalExtracted !== result.inserted + result.duplicatesEquivalent) {
        throw new Error('BANCA_DNA_FINALIZATION_CLASSIFICATION_MISMATCH')
      }
      return result
    },
  }
}
