import 'server-only'

import type { SupabaseClient } from '@supabase/supabase-js'
import { createAdminClient } from '@/lib/supabase/admin'
import { createClient } from '@/lib/supabase/server'
import { loadAuthorizedCatalog, readAllPages } from './load-catalog'
import {
  buildNormalizedSelectionTaxonomy,
  type NormalizedCatalogContentRow,
  type NormalizedCatalogLinkRow,
  type NormalizedSelectionCatalog,
  type NormalizedSelectionExam,
} from './selection'

export interface NormalizedSelectionCatalogResult {
  catalog: NormalizedSelectionCatalog
  error: string | null
}

const emptyCatalog: NormalizedSelectionCatalog = { contests: [], exams: [], taxonomy: [] }
const normalizedText = (value: unknown) => typeof value === 'string' ? value.trim() : ''

export async function listarProvasDoConcurso(contestId: number): Promise<NormalizedSelectionExam[]> {
  const admin = createAdminClient()
  const { data, error } = await admin.from('provas')
    .select('id, concurso_id, codigo_prova, nome, cargo, especialidade')
    .eq('concurso_id', contestId)
    .eq('ativo', true)
    .order('codigo_prova', { ascending: true })
  if (error) throw new Error('CATALOGO_PROVAS_INDISPONIVEL')
  return (data ?? []).map((row) => ({
    id: Number(row.id),
    contestId: Number(row.concurso_id),
    code: normalizedText(row.codigo_prova),
    name: normalizedText(row.nome),
    role: normalizedText(row.cargo) || null,
    specialty: normalizedText(row.especialidade) || null,
  }))
}

export async function loadNormalizedTaxonomyForContest(admin: SupabaseClient, contestId: number) {
  const [links, contents] = await Promise.all([
    readAllPages<NormalizedCatalogLinkRow>(async (start, end) => {
      const { data, error } = await admin.from('prova_conteudos')
      .select('prova_id, conteudo_id, concurso_id, ativo, disciplina_ordem, assunto_ordem, subassunto_ordem, ordem')
      .eq('concurso_id', contestId)
      .eq('ativo', true)
      .order('prova_id', { ascending: true })
      .order('disciplina_ordem', { ascending: true, nullsFirst: false })
      .order('assunto_ordem', { ascending: true, nullsFirst: false })
      .order('subassunto_ordem', { ascending: true, nullsFirst: false })
      .order('ordem', { ascending: true, nullsFirst: false })
      .order('conteudo_id', { ascending: true })
      .range(start, end)
      if (error) throw new Error('CATALOGO_TAXONOMIA_INDISPONIVEL')
      return (data ?? []) as NormalizedCatalogLinkRow[]
    }),
    readAllPages<NormalizedCatalogContentRow>(async (start, end) => {
      const { data, error } = await admin.from('conteudos_catalogo')
      .select('id, concurso_id, disciplina, assunto, subassunto, ativo')
      .eq('concurso_id', contestId)
      .eq('ativo', true)
      .order('id', { ascending: true })
      .range(start, end)
      if (error) throw new Error('CATALOGO_TAXONOMIA_INDISPONIVEL')
      return (data ?? []) as NormalizedCatalogContentRow[]
    }),
  ])
  return buildNormalizedSelectionTaxonomy(links, contents)
}

export async function loadAuthorizedNormalizedCatalog(): Promise<NormalizedSelectionCatalogResult> {
  const userClient = await createClient()
  const { data: { user }, error: authError } = await userClient.auth.getUser()
  if (authError || !user) return { catalog: emptyCatalog, error: 'Sua sessão expirou. Entre novamente.' }

  try {
    const catalog = await loadAuthorizedCatalog({
      async listAuthorizedContests() {
        return readAllPages(async (start, end) => {
          const { data, error } = await userClient.rpc('listar_concursos_autorizados').range(start, end)
          if (error || !Array.isArray(data)) throw new Error('CATALOGO_ACESSO_INDISPONIVEL')
          return data.map((row) => ({
            id: Number(row.concurso_id),
            name: normalizedText(row.nome),
            year: typeof row.ano === 'number' ? row.ano : null,
            board: normalizedText(row.banca),
          }))
        })
      },
      async loadContest(contestId) {
        const admin = createAdminClient()
        const [exams, taxonomy] = await Promise.all([listarProvasDoConcurso(contestId), loadNormalizedTaxonomyForContest(admin, contestId)])
        return { exams, taxonomy }
      },
    })
    return { catalog, error: null }
  } catch (error) {
    const knownErrors = ['CATALOGO_ACESSO_INDISPONIVEL', 'CATALOGO_PROVAS_INDISPONIVEL', 'CATALOGO_TAXONOMIA_INDISPONIVEL']
    const code = error instanceof Error && knownErrors.includes(error.message) ? error.message : 'CATALOGO_ERRO_DESCONHECIDO'
    console.error('[RAG_CATALOG]', { code })
    return { catalog: emptyCatalog, error: 'Não foi possível carregar o catálogo programático.' }
  }
}
