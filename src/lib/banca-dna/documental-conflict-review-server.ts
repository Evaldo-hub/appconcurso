import 'server-only'

import { z } from 'zod'
import { createClient } from '@/lib/supabase/server'
import { requireAdmin } from '@/lib/supabase/require-admin'
import {
  createDocumentalConflictReviewService,
  DocumentalConflictReviewError,
  type DocumentalConflictReviewRepository,
} from './documental-conflict-review'

function repository(): DocumentalConflictReviewRepository {
  async function rpc(name: string, args: Record<string, unknown> = {}) {
    const db = await createClient()
    const { data, error } = await db.rpc(name, args)
    if (error) {
      if (error.code === 'P0002') throw new DocumentalConflictReviewError('not-found', { cause: error })
      if (error.code === '40001') throw new DocumentalConflictReviewError('stale', { cause: error })
      throw new Error(`BANCA_DNA_CONFLICT_REVIEW_RPC_FAILED:${name}`, { cause: error })
    }
    return data
  }

  return {
    async listConflictReviews(offset) {
      return rpc('banca_dna_listar_conflitos_revisao', {
        p_conflito: null, p_limite: 50, p_offset: offset,
      })
    },
    async getConflictReview(conflictId) {
      return rpc('banca_dna_listar_conflitos_revisao', {
        p_conflito: conflictId, p_limite: 1, p_offset: 0,
      })
    },
    async reviewConflict(value) {
      return z.string().uuid().parse(await rpc('banca_dna_revisar_conflito', {
        p_conflito: value.conflito_id,
        p_anterior: value.token_revisao,
        p_questoes: value.decisoes.map((decision) => ({
          numero: decision.numero,
          aceitas: decision.aceitas,
          rejeitadas: decision.rejeitadas,
        })),
        p_justificativa: value.justificativa,
        p_evidencia: value.evidencia,
      }))
    },
  }
}

export const documentalConflictReviewService = createDocumentalConflictReviewService({
  authorize: requireAdmin,
  repository,
})
