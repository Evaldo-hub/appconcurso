import { z } from 'zod'

export const generationBoardProfileSchema = z.object({
  id: z.string().uuid(),
  versao: z.number().int().positive(),
  banca: z.string().trim().min(1),
  disciplina: z.string().trim().min(1),
  area_cargo: z.string().trim().min(1),
  estatisticas: z.object({
    quantidade_questoes: z.number().int().positive(),
    media_palavras_enunciado: z.number().nonnegative(),
    enunciados_com_interrogacao: z.number().int().nonnegative(),
    distribuicao_gabaritos: z.array(z.object({
      alternativa: z.enum(['A', 'B', 'C', 'D', 'E']),
      quantidade: z.number().int().nonnegative(),
    })).length(5),
  }),
})

export type GenerationBoardProfile = z.infer<typeof generationBoardProfileSchema>

export interface ApprovedBoardProfileRow {
  id: string
  banca: string
  disciplina: string
  area_cargo: string
  versao: number
  perfil: unknown
}

export interface BoardProfileScope {
  banca: string
  disciplina: string
  area_cargo: string
}

const perfilMetricsSchema = z.object({
  quantidade_questoes: z.number(),
  palavras_enunciado: z.object({ media: z.number() }),
  enunciados_com_interrogacao: z.number(),
  distribuicao_gabaritos: z.array(z.object({ alternativa: z.string(), quantidade: z.number() })),
})

// Normaliza textos para comparação sem diferenças de caixa, acento composto ou espaços.
export function normalizeProfileText(value: string) {
  return value.normalize('NFC').trim().replace(/\s+/g, ' ').toLocaleLowerCase('pt-BR')
}

// Retorna apenas as estatísticas usadas na geração. Perfil com formato inválido é descartado.
export function summarizeBoardProfile(row: ApprovedBoardProfileRow): GenerationBoardProfile | null {
  const metrics = perfilMetricsSchema.safeParse(row.perfil)
  if (!metrics.success) return null
  const parsed = generationBoardProfileSchema.safeParse({
    id: row.id,
    versao: row.versao,
    banca: row.banca,
    disciplina: row.disciplina,
    area_cargo: row.area_cargo,
    estatisticas: {
      quantidade_questoes: metrics.data.quantidade_questoes,
      media_palavras_enunciado: metrics.data.palavras_enunciado.media,
      enunciados_com_interrogacao: metrics.data.enunciados_com_interrogacao,
      distribuicao_gabaritos: metrics.data.distribuicao_gabaritos,
    },
  })
  return parsed.success ? parsed.data : null
}

// Seleciona somente perfis aprovados que coincidam com o escopo. Em caso de versões múltiplas, usa a mais recente.
export function pickApprovedBoardProfile(rows: ApprovedBoardProfileRow[], scope: BoardProfileScope): GenerationBoardProfile | null {
  const banca = normalizeProfileText(scope.banca)
  const disciplina = normalizeProfileText(scope.disciplina)
  const area = normalizeProfileText(scope.area_cargo)
  const matching = rows
    .filter((row) => normalizeProfileText(row.banca) === banca
      && normalizeProfileText(row.disciplina) === disciplina
      && normalizeProfileText(row.area_cargo) === area)
    .sort((a, b) => b.versao - a.versao)
  for (const row of matching) {
    const summary = summarizeBoardProfile(row)
    if (summary) return summary
  }
  return null
}

// Bloco de prompt. Sem perfil aprovado, retorna vazio e o prompt permanece idêntico ao atual.
export function buildBoardProfilePromptSection(profile: GenerationBoardProfile | null | undefined) {
  if (!profile) return ''
  const { estatisticas } = profile
  const gabaritos = estatisticas.distribuicao_gabaritos.map((item) => `${item.alternativa}=${item.quantidade}`).join(', ')
  return `
PERFIL DA BANCA (DNA aprovado, versão ${profile.versao}, ${estatisticas.quantidade_questoes} questões analisadas):
- Média de palavras por enunciado: ${estatisticas.media_palavras_enunciado.toFixed(1)}
- Enunciados com interrogação: ${estatisticas.enunciados_com_interrogacao}
- Distribuição histórica de gabaritos: ${gabaritos}
Adapte a redação, a extensão e a forma de cobrança ao estilo desta banca.
Não altere o conteúdo, as fontes ou o gabarito, que continuam exigidos pelo CONTEXTO RAG.
Não escolha o gabarito para imitar a frequência histórica.
`
}
