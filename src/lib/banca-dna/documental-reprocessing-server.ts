import 'server-only'

import { createClient } from '@/lib/supabase/server'
import { requireAdmin } from '@/lib/supabase/require-admin'
import { collectReprocessingCandidatePages, createDocumentalReprocessingService } from './documental-reprocessing'

export const documentalReprocessingService = createDocumentalReprocessingService({
  authorize: requireAdmin,
  async reprocess(input) {
    const db = await createClient()
    const { data, error } = await db.rpc('banca_dna_reprocessar_snapshot_documental', {
      p_tarefa_anterior: input.tarefa_anterior_id,
      p_inventario: input.inventario_id,
      p_justificativa: input.justificativa,
    })
    if (error) throw new Error('BANCA_DNA_REPROCESSING_FAILED', { cause: error })
    return data
  },
  async listCandidates(taskIds) {
    const db = await createClient()
    return collectReprocessingCandidatePages(async (start, end) => {
      const { data, error, count } = await db.rpc('banca_dna_listar_inventarios_reprocessamento', {
        p_tarefas: taskIds,
      }, { count: 'exact' }).order('tarefa_id').order('inventario_id').range(start, end)
      if (error) throw new Error('BANCA_DNA_REPROCESSING_LIST_FAILED', { cause: error })
      return { rows: data, count }
    })
  },
})
