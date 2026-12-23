'use server'

import { revalidatePath } from 'next/cache'
import { redirect } from 'next/navigation'
import { z } from 'zod'
import { documentalInventoryService } from '@/lib/banca-dna/documental-inventory-server'
import { documentalReprocessingService } from '@/lib/banca-dna/documental-reprocessing-server'
import { historicalImportService } from '@/lib/banca-dna/historical-import-server'
import {
  activateHistoricalDocumentVersion,
  uploadHistoricalDocumentVersion,
} from '@/lib/banca-dna/documental-inventory-server'
import { requireAdmin } from '@/lib/supabase/require-admin'

const page = '/admin/dna-bancas/provas'

export async function importHistoricalExam(form: FormData) {
  await requireAdmin()
  const parsedId = z.string().uuid().safeParse(form.get('id'))
  if (!parsedId.success) redirect(`${page}?erro=entrada`)
  try {
    const exam = form.get('prova')
    const answers = form.get('gabarito')
    if (!(exam instanceof File)) throw new Error('BANCA_DNA_INVALID_PDF')
    if (answers !== null && !(answers instanceof File)) throw new Error('BANCA_DNA_INVALID_PDF')
    await historicalImportService.create({
      id: parsedId.data, banca: form.get('banca'), instituicao: form.get('instituicao'),
      concurso: form.get('concurso'), ano: form.get('ano'), cargo: form.get('cargo'), disciplina: form.get('disciplina'),
    }, exam, answers instanceof File && answers.size > 0 ? answers : undefined)
  } catch (error) {
    console.error('BANCA_DNA_IMPORT_FAILED', { errorName: error instanceof Error ? error.name : 'UnknownError',
      code: error instanceof Error && /^BANCA_DNA_[A-Z_]+$/.test(error.message) ? error.message : 'IMPORT_FAILED' })
    redirect(`${page}?erro=importacao&tentativa=${parsedId.data}`)
  }
  revalidatePath(page)
  redirect(`${page}?sucesso=importacao`)
}

export async function requestExtraction(form: FormData) {
  await requireAdmin()
  try {
    await historicalImportService.enqueue(form.get('prova_id'))
  } catch (error) {
    console.error('BANCA_DNA_ENQUEUE_FAILED', { errorName: error instanceof Error ? error.name : 'UnknownError' })
    redirect(`${page}?erro=fila`)
  }
  revalidatePath(page)
  redirect(`${page}?sucesso=fila`)
}

export async function registerHistoricalDocumentVersion(form: FormData) {
  await requireAdmin()
  const parsed = z.object({
    prova_id: z.string().uuid(),
    tipo: z.enum(['prova', 'gabarito']),
    activate: z.boolean(),
  }).safeParse({
    prova_id: form.get('prova_id'),
    tipo: form.get('tipo'),
    activate: form.get('activate') === 'on',
  })
  if (!parsed.success) redirect(`${page}?erro=versao`)
  try {
    const file = form.get('documento')
    if (!(file instanceof File)) throw new Error('BANCA_DNA_INVALID_PDF')
    await uploadHistoricalDocumentVersion(parsed.data, file)
  } catch (error) {
    console.error('BANCA_DNA_VERSION_UPLOAD_FAILED', {
      errorName: error instanceof Error ? error.name : 'UnknownError',
      code: error instanceof Error && /^BANCA_DNA_[A-Z_]+$/.test(error.message) ? error.message : 'VERSION_UPLOAD_FAILED',
    })
    redirect(`${page}?erro=versao`)
  }
  revalidatePath(page)
  redirect(`${page}?sucesso=versao`)
}

export async function activateHistoricalVersion(form: FormData) {
  await requireAdmin()
  try {
    await activateHistoricalDocumentVersion(form.get('documento_id'))
  } catch (error) {
    console.error('BANCA_DNA_VERSION_ACTIVATION_FAILED', {
      errorName: error instanceof Error ? error.name : 'UnknownError',
      code: error instanceof Error && /^BANCA_DNA_[A-Z_]+$/.test(error.message) ? error.message : 'VERSION_ACTIVATION_FAILED',
    })
    redirect(`${page}?erro=versao`)
  }
  revalidatePath(page)
  redirect(`${page}?sucesso=versao`)
}

export async function attestMultipageConfirmation(form: FormData) {
  await requireAdmin()
  const parsed = z.object({
    confirmacao_id: z.string().uuid(),
    completude_atestada: z.literal(true),
    justificativa: z.string().trim().min(1).max(2000),
  }).safeParse({
    confirmacao_id: form.get('confirmacao_id'),
    completude_atestada: form.get('completude_atestada') === 'on',
    justificativa: form.get('justificativa'),
  })
  if (!parsed.success) redirect(`${page}?erro=atestacao`)
  try {
    await documentalInventoryService.attestMultipage(parsed.data)
  } catch (error) {
    console.error('BANCA_DNA_MULTIPAGE_ATTESTATION_FAILED', {
      errorName: error instanceof Error ? error.name : 'UnknownError',
    })
    redirect(`${page}?erro=atestacao`)
  }
  revalidatePath(page)
  redirect(`${page}?sucesso=atestacao`)
}

export async function reprocessHistoricalSnapshot(form: FormData) {
  await requireAdmin()
  try {
    await documentalReprocessingService.reprocess({
      tarefa_anterior_id: form.get('tarefa_anterior_id'),
      inventario_id: form.get('inventario_id'),
      justificativa: form.get('justificativa'),
    })
  } catch (error) {
    const cause = error instanceof Error ? error.cause : undefined
    const databaseCode = cause && typeof cause === 'object' && 'code' in cause
      && typeof cause.code === 'string' && /^[A-Z0-9]{5}$/.test(cause.code)
      ? cause.code : undefined
    console.error('BANCA_DNA_REPROCESSING_FAILED', {
      errorName: error instanceof Error ? error.name : 'UnknownError',
      databaseCode,
    })
    redirect(`${page}?erro=reprocessamento`)
  }
  revalidatePath(page)
  redirect(`${page}?sucesso=reprocessamento`)
}
