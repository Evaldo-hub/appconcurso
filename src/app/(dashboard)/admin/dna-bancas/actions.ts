'use server'

import { revalidatePath } from 'next/cache'
import { redirect } from 'next/navigation'
import { boardProfileService } from '@/lib/banca-dna/profile-server'
import { requireAdmin } from '@/lib/supabase/require-admin'

const page = '/admin/dna-bancas'

export async function createCandidateAction(formData: FormData) {
  await requireAdmin()
  try {
    const raw = formData.get('perfil_json')
    if (typeof raw !== 'string' || raw.trim().length === 0) throw new Error('BANCA_DNA_EMPTY_PROFILE')
    await boardProfileService.save(JSON.parse(raw))
  } catch (error) {
    console.error('DNA_BANCA_CREATE_FAILED', { errorName: error instanceof Error ? error.name : 'UnknownError' })
    redirect(`${page}?erro=criacao`)
  }
  revalidatePath(page)
  redirect(`${page}?sucesso=candidato-criado`)
}

export async function reviewCandidateAction(formData: FormData) {
  await requireAdmin()
  try {
    await boardProfileService.review({
      id: formData.get('id'),
      decisao: formData.get('decisao'),
      justificativa: formData.get('justificativa') ?? '',
    })
  } catch (error) {
    console.error('DNA_BANCA_REVIEW_FAILED', { errorName: error instanceof Error ? error.name : 'UnknownError' })
    redirect(`${page}?erro=revisao`)
  }
  revalidatePath(page)
  redirect(`${page}?sucesso=revisado`)
}
