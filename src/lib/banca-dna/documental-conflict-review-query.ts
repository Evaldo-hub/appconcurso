import { z } from 'zod'

export const MAX_CONFLICT_REVIEW_PAGE = 20001

const querySchema = z.object({
  pagina: z.string().regex(/^[1-9][0-9]*$/).transform(Number)
    .pipe(z.number().int().max(MAX_CONFLICT_REVIEW_PAGE)).optional(),
  conflito: z.string().uuid().optional(),
})

export function parseConflictReviewQuery(params: Record<string, string | string[] | undefined>) {
  const parsed = querySchema.safeParse({ pagina: params.pagina, conflito: params.conflito })
  if (!parsed.success) return { success: false as const }
  return {
    success: true as const,
    page: parsed.data.pagina ?? 1,
    conflictId: parsed.data.conflito,
  }
}
