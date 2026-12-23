import 'server-only'

import { createAdminClient } from '@/lib/supabase/admin'
import { requireAdmin } from '@/lib/supabase/require-admin'
import { createClient } from '@/lib/supabase/server'
import { createHistoricalImportService, IMPORT_PDF_LIMIT, type HistoricalImportRepository } from './historical-import'
import { assertHistoricalBucket, HISTORICAL_BUCKET } from './historical-bucket'
export { HISTORICAL_BUCKET } from './historical-bucket'

function repository(): HistoricalImportRepository {
  const db = createAdminClient()
  const bucket = db.storage.from(HISTORICAL_BUCKET)
  let verified = false
  async function checkBucket() {
    if (verified) return
    const { data, error } = await db.storage.getBucket(HISTORICAL_BUCKET)
    if (error || !data) throw new Error('BANCA_DNA_PRIVATE_BUCKET_UNAVAILABLE')
    assertHistoricalBucket(data)
    verified = true
  }
  return {
    async prepare(id, data) {
      await checkBucket()
      const session = await createClient()
      const { error } = await session.rpc('banca_dna_preparar_importacao', { p_id: id, p_dados: data })
      if (error) throw new Error('BANCA_DNA_RPC_FAILED:banca_dna_preparar_importacao', { cause: error })
    },
    async upload(path, bytes) {
      await checkBucket()
      const { error } = await bucket.upload(path, bytes, { contentType: 'application/pdf', upsert: false })
      if (error && error.status !== 409) throw new Error('BANCA_DNA_STORAGE_UPLOAD_FAILED', { cause: error })
    },
    async download(path) {
      await checkBucket()
      const { data, error } = await bucket.download(path)
      if (error || !data || data.size > IMPORT_PDF_LIMIT) throw new Error('BANCA_DNA_STORAGE_DOWNLOAD_FAILED', { cause: error })
      return new Uint8Array(await data.arrayBuffer())
    },
    async complete(id) {
      const session = await createClient()
      const { data, error } = await session.rpc('banca_dna_concluir_importacao', { p_id: id })
      if (error) throw new Error('BANCA_DNA_RPC_FAILED:banca_dna_concluir_importacao', { cause: error })
      return data
    },
    async enqueue(exam) {
      const session = await createClient()
      const { data, error } = await session.rpc('banca_dna_solicitar_extracao', { p_prova: exam })
      if (error) throw new Error('BANCA_DNA_RPC_FAILED:banca_dna_solicitar_extracao', { cause: error })
      return data
    },
  }
}

export const historicalImportService = createHistoricalImportService({ authorize: requireAdmin, repository })
