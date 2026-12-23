import 'server-only'

import { randomUUID } from 'node:crypto'
import { z } from 'zod'
import { createAdminClient } from '@/lib/supabase/admin'
import { createClient } from '@/lib/supabase/server'
import { requireAdmin } from '@/lib/supabase/require-admin'
import { assertHistoricalBucket, HISTORICAL_BUCKET } from './historical-bucket'
import {
  createDocumentalInventoryService,
  type DocumentalDocumentVersion,
  type DocumentalInventoryRepository,
} from './documental-inventory'
import { IMPORT_PDF_LIMIT } from './historical-import'
import {
  validateHistoricalPdf,
  verifyHistoricalPdfHash,
  type HistoricalFile,
} from './historical-documents'

const uuid = z.string().uuid()
const versionUploadInput = z.object({
  prova_id: uuid,
  tipo: z.enum(['prova', 'gabarito']),
  activate: z.boolean(),
}).strict()

function repository(): DocumentalInventoryRepository {
  async function rpc(name: string, args: Record<string, unknown> = {}) {
    const db = await createClient()
    const { data, error } = await db.rpc(name, args)
    if (error) throw new Error(`BANCA_DNA_DOCUMENTAL_RPC_FAILED:${name}`, { cause: error })
    return data
  }

  return {
    async registerDocumentVersion(value: DocumentalDocumentVersion) {
      return z.number().int().positive().parse(await rpc('banca_dna_registrar_versao_documento', {
        p_documento: value.documento_id,
        p_prova: value.prova_id,
        p_tipo: value.tipo,
        p_nome_original: value.nome_original,
        p_caminho_privado: value.caminho_privado,
        p_sha256: value.documento_sha256,
        p_tamanho_bytes: value.tamanho_bytes,
      }))
    },
    async activateDocumentVersion(documentId) {
      return z.number().int().positive().parse(await rpc('banca_dna_ativar_versao_documento', {
        p_documento: documentId,
      }))
    },
    async registerInventory(value) {
      return z.string().uuid().parse(await rpc('banca_dna_registrar_inventario', {
        p_documento: value.documento_id,
        p_sha256: value.documento_sha256,
        p_identificacao: value.identificacao,
        p_fonte_url: value.fonte_url,
        p_total_paginas: value.total_paginas,
        p_quantidade: value.quantidade_declarada,
        p_numeros: value.numeros,
        p_evidencia_pagina: value.evidencia_pagina,
        p_evidencia: value.evidencia,
        p_regra: value.versao_regra,
        p_exclusoes: value.exclusoes,
      }))
    },
    async confirmFormat(value) {
      return z.string().uuid().parse(await rpc('banca_dna_confirmar_formato', {
        p_inventario: value.inventario_id,
        p_sha256: value.documento_sha256,
        p_modalidade: value.modalidade,
        p_numeros: value.numeros,
        p_pagina_inicial: value.pagina_inicial,
        p_pagina_final: value.pagina_final,
        p_evidencia_pagina: value.evidencia_pagina,
        p_evidencia: value.evidencia,
        p_formato: value.formato,
        p_regra: value.versao_regra,
        p_evidencias: value.evidencias,
      }))
    },
    async revokeConfirmation(confirmationId, reason) {
      await rpc('banca_dna_revogar_confirmacao', {
        p_confirmacao: confirmationId,
        p_justificativa: reason,
      })
    },
    async revokeDocumentVersion(documentId, reason) {
      return rpc('banca_dna_revogar_documento', {
        p_documento: documentId,
        p_justificativa: reason,
      })
    },
    async generateDecisionManifest(inventoryId) {
      return rpc('banca_dna_gerar_manifesto_decisoes', { p_inventario: inventoryId })
    },
    async registerConflict(value) {
      return z.string().uuid().parse(await rpc('banca_dna_registrar_conflito', {
        p_inventario: value.inventario_id,
        p_numero: value.numero,
        p_confirmacao: value.confirmacao_id,
        p_tipo: value.tipo,
        p_descricao: value.descricao,
      }))
    },
    async resolveConflict(value) {
      return z.string().uuid().parse(await rpc('banca_dna_resolver_conflito', {
        p_conflito: value.conflito_id,
        p_decisao: JSON.stringify({ aceitas: value.aceitas, rejeitadas: value.rejeitadas }),
        p_justificativa: value.justificativa,
        p_evidencia: value.evidencia,
      }))
    },
    async attestMultipage(value) {
      await rpc('banca_dna_atestar_confirmacao_multipagina', {
        p_confirmacao: value.confirmacao_id,
        p_completude_atestada: value.completude_atestada,
        p_justificativa: value.justificativa,
      })
    },
    async listMultipageAttestations(proofIds) {
      return rpc('banca_dna_listar_atestacoes_multipagina', { p_provas: proofIds })
    },
    async coverage(inventoryId) {
      return rpc('banca_dna_cobertura_relatorio', { p_inventario: inventoryId })
    },
    async listInventories(provaId) {
      return rpc('banca_dna_listar_inventarios', { p_prova: provaId ?? null })
    },
    async audit(inventoryId) {
      return rpc('banca_dna_listar_auditoria', { p_inventario: inventoryId })
    },
    async auditDocument(provaId, documentId) {
      return rpc('banca_dna_listar_auditoria_documental', {
        p_prova: provaId,
        p_documento: documentId ?? null,
      })
    },
  }
}

export const documentalInventoryService = createDocumentalInventoryService({
  authorize: requireAdmin,
  repository,
})

export async function uploadHistoricalDocumentVersion(raw: unknown, file: HistoricalFile) {
  await requireAdmin()
  const input = versionUploadInput.parse(raw)
  if (!file || file.type.toLowerCase() !== 'application/pdf' || file.size > IMPORT_PDF_LIMIT) {
    throw new Error('BANCA_DNA_INVALID_PDF')
  }
  const pdf = await validateHistoricalPdf(file)
  if (pdf.bytes.length > IMPORT_PDF_LIMIT) throw new Error('BANCA_DNA_INVALID_PDF')

  const documentId = randomUUID()
  const path = `${input.prova_id}/versions/${documentId}/${input.tipo}.pdf`
  const admin = createAdminClient()
  const { data: bucketData, error: bucketError } = await admin.storage.getBucket(HISTORICAL_BUCKET)
  if (bucketError || !bucketData) throw new Error('BANCA_DNA_PRIVATE_BUCKET_UNAVAILABLE')
  assertHistoricalBucket(bucketData)

  const storage = admin.storage.from(HISTORICAL_BUCKET)
  const { error: uploadError } = await storage.upload(path, pdf.bytes, {
    contentType: 'application/pdf',
    upsert: false,
  })
  if (uploadError) throw new Error('BANCA_DNA_STORAGE_UPLOAD_FAILED', { cause: uploadError })

  const { data, error: downloadError } = await storage.download(path)
  if (downloadError || !data || data.size !== pdf.bytes.length || data.size > IMPORT_PDF_LIMIT) {
    throw new Error('BANCA_DNA_STORAGE_DOWNLOAD_FAILED', { cause: downloadError })
  }
  const storedBytes = new Uint8Array(await data.arrayBuffer())
  verifyHistoricalPdfHash(storedBytes, pdf.sha256)

  const documentVersion: DocumentalDocumentVersion = {
    documento_id: documentId,
    prova_id: input.prova_id,
    tipo: input.tipo,
    nome_original: file.name,
    caminho_privado: path,
    documento_sha256: pdf.sha256,
    tamanho_bytes: storedBytes.length,
  }
  const version = await documentalInventoryService.registerDocumentVersion(documentVersion)
  if (input.activate) await documentalInventoryService.activateDocumentVersion({ documento_id: documentId })
  return { documentId, version }
}

export async function activateHistoricalDocumentVersion(raw: unknown) {
  return documentalInventoryService.activateDocumentVersion({ documento_id: uuid.parse(raw) })
}
