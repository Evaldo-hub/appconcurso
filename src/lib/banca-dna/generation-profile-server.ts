import 'server-only'

import { createAdminClient } from '@/lib/supabase/admin'
import { pickApprovedBoardProfile, type ApprovedBoardProfileRow, type BoardProfileScope, type GenerationBoardProfile } from './generation-profile'

// Leitura server-side de perfis aprovados para a geração. Não exige sessão de administrador.
// Qualquer falha retorna null, preservando o fluxo atual sem DNA.
export async function findApprovedBoardProfileForGeneration(scope: BoardProfileScope): Promise<GenerationBoardProfile | null> {
  const db = createAdminClient()
  const { data, error } = await db
    .from('banca_perfis')
    .select('id, banca, disciplina, area_cargo, versao, perfil')
    .eq('status', 'approved')
    .limit(1000)
  if (error) throw new Error(`BANCA_DNA_APPROVED_LOOKUP_FAILED: ${error.message}`)
  return pickApprovedBoardProfile((data ?? []) as ApprovedBoardProfileRow[], scope)
}

export async function loadBoardProfileForStudyBatch(input: { concursoId: number; banca: string; disciplina: string }): Promise<GenerationBoardProfile | null> {
  try {
    const { data: contest, error } = await createAdminClient()
      .from('concursos')
      .select('cargo')
      .eq('id', input.concursoId)
      .maybeSingle()
    if (error) throw new Error(`CONCURSO_LOOKUP_FAILED: ${error.message}`)
    const area = contest?.cargo?.trim()
    if (!area) return null
    const profile = await findApprovedBoardProfileForGeneration({ banca: input.banca, disciplina: input.disciplina, area_cargo: area })
    console.info('study_rag_batch', { event: 'board_profile_lookup', applied: Boolean(profile), perfil_id: profile?.id ?? null, versao: profile?.versao ?? null })
    return profile
  } catch (error) {
    console.warn('study_rag_batch', { event: 'board_profile_lookup_failed', error_name: error instanceof Error ? error.name : 'UnknownError' })
    return null
  }
}
