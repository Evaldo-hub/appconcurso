'use server'

import { revalidatePath } from 'next/cache'
import { redirect } from 'next/navigation'
import { z } from 'zod'
import { DocumentalConflictReviewError } from '@/lib/banca-dna/documental-conflict-review'
import { documentalConflictReviewService } from '@/lib/banca-dna/documental-conflict-review-server'
import { documentalInventoryService } from '@/lib/banca-dna/documental-inventory-server'
import { requireAdmin } from '@/lib/supabase/require-admin'

const page = '/admin/dna-bancas/provas/revisoes'
const detailPage = (conflictId: string, query: string) =>
  `${page}?conflito=${encodeURIComponent(conflictId)}&${query}`

export async function revokeHistoricalDocument(formData: FormData) {
  await requireAdmin()
  const parsed = z.object({
    documento_id: z.string().uuid(),
    justificativa: z.string().trim().min(1).max(2000),
  }).safeParse({
    documento_id: formData.get('documento_id'),
    justificativa: formData.get('justificativa'),
  })
  if (!parsed.success) redirect(`${page}?revogacao=entrada`)

  let result: Awaited<ReturnType<typeof documentalInventoryService.revokeDocumentVersion>>
  try {
    result = await documentalInventoryService.revokeDocumentVersion(parsed.data)
  } catch (error) {
    console.error('BANCA_DNA_DOCUMENT_REVOCATION_FAILED', {
      errorName: error instanceof Error ? error.name : 'UnknownError',
    })
    redirect(`${page}?revogacao=falha`)
  }
  revalidatePath(page)
  redirect(`${page}?revogacao=${result.status === 'ja_revogado' ? 'ja_revogado' : 'revogado'}`)
}

export async function generateDecisionManifest(formData: FormData) {
  await requireAdmin()
  const parsed = z.object({ inventario_id: z.string().uuid() }).safeParse({
    inventario_id: formData.get('inventario_id'),
  })
  if (!parsed.success) redirect(`${page}?manifesto=entrada`)

  try {
    await documentalInventoryService.generateDecisionManifest(parsed.data.inventario_id)
  } catch (error) {
    console.error('BANCA_DNA_DECISION_MANIFEST_FAILED', {
      errorName: error instanceof Error ? error.name : 'UnknownError',
    })
    redirect(`${page}?manifesto=falha`)
  }
  revalidatePath(page)
  redirect(`${page}?manifesto=gerado`)
}

export async function reviewDocumentalConflict(formData: FormData) {
  await requireAdmin()
  const parsed = z.object({
    conflito_id: z.string().uuid(),
    token_revisao: z.string().uuid().nullable(),
    justificativa: z.string().trim().min(1).max(2000),
    evidencia: z.string().trim().min(1).max(4000),
  }).safeParse({
    conflito_id: formData.get('conflito_id'),
    token_revisao: formData.get('token_revisao') === '' ? null : formData.get('token_revisao'),
    justificativa: formData.get('justificativa'),
    evidencia: formData.get('evidencia'),
  })
  if (!parsed.success) redirect(`${page}?erro=entrada`)

  const decisions = new Map<number, { numero: number; aceitas: string[]; rejeitadas: string[] }>()
  const seenFields = new Set<string>()
  for (const [field, rawValue] of formData.entries()) {
    if (!field.startsWith('decision:')) continue
    const match = /^decision:([1-9][0-9]{0,6}):([0-9a-f-]{36})$/i.exec(field)
    if (!match || typeof rawValue !== 'string' || seenFields.has(field)) {
      redirect(`${page}?erro=entrada`)
    }
    const numero = Number(match[1])
    const confirmacaoId = z.string().uuid().safeParse(match[2])
    if (!confirmacaoId.success || (rawValue !== 'aceita' && rawValue !== 'rejeitada')) {
      redirect(`${page}?erro=entrada`)
    }
    seenFields.add(field)
    const decision = decisions.get(numero) ?? { numero, aceitas: [], rejeitadas: [] }
    decision[rawValue === 'aceita' ? 'aceitas' : 'rejeitadas'].push(confirmacaoId.data)
    decisions.set(numero, decision)
  }

  try {
    await documentalConflictReviewService.review({
      ...parsed.data,
      decisoes: [...decisions.values()],
    })
  } catch (error) {
    console.error('BANCA_DNA_CONFLICT_REVIEW_FAILED', {
      errorName: error instanceof Error ? error.name : 'UnknownError',
      kind: error instanceof DocumentalConflictReviewError ? error.kind : 'operation_failed',
    })
    redirect(detailPage(
      parsed.data.conflito_id,
      `erro=${error instanceof DocumentalConflictReviewError && error.kind === 'stale' ? 'obsoleta' : 'revisao'}`,
    ))
  }
  revalidatePath(page)
  redirect(detailPage(parsed.data.conflito_id, 'sucesso=1'))
}
