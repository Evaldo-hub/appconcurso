import { NextRequest, NextResponse } from 'next/server'
import { z } from 'zod'
import { createClient } from '@/lib/supabase/server'
import { createAdminClient } from '@/lib/supabase/admin'
import { generateStudyQuestionAction } from '@/app/(dashboard)/questoes/gerar/actions'
import { buildLegacyGenerationResponse, studyFlowErrorResponses } from '@/lib/study/legacy-generation-response'

/*
 * A geração usa o mesmo fluxo RAG de /questoes/gerar, que aceita apenas
 * lotes de 1, 5 ou 10 questões. A dificuldade é recebida por
 * compatibilidade, mas o fluxo RAG não a utiliza.
 */
const inputSchema = z.object({
  concurso_id: z.coerce.number().int().positive(),
  prova_id: z.coerce.number().int().positive(),
  disciplina: z.string().trim().min(1).max(200),
  assunto: z.string().trim().min(1).max(300),
  banca: z.string().trim().min(1).max(200),
  dificuldade: z.enum(['Fácil', 'Média', 'Difícil']),
  quantidade: z.coerce.number().int().refine((value) => [1, 5, 10].includes(value)),
})

const json = (
  body: Record<string, unknown>,
  status = 200,
) => NextResponse.json(body, { status })

export async function POST(request: NextRequest) {
  try {
    /*
     * 1. Validação da origem da requisição
     */
    const expectedOrigin = process.env.NEXT_PUBLIC_APP_URL
    const origin = request.headers.get('origin')

    if (
      expectedOrigin &&
      origin &&
      origin !== expectedOrigin
    ) {
      return json(
        { error: 'Origem não permitida.' },
        403,
      )
    }

    /*
     * 2. Usuário autenticado
     */
    const supabase = await createClient()

    const {
      data: { user },
      error: authError,
    } = await supabase.auth.getUser()

    if (authError || !user) {
      return json(
        { error: 'Sessão inválida ou expirada.' },
        401,
      )
    }

    /*
     * 3. Validação dos dados recebidos
     */
    const body = await request
      .json()
      .catch(() => null)

    const parsed = inputSchema.safeParse(body)

    if (!parsed.success) {
      return json(
        { error: 'Revise os campos da geração.' },
        400,
      )
    }

    const input = parsed.data
    const admin = createAdminClient()

    /*
     * 4. Validação do acesso do usuário
     */
    const {
      data: hasAccess,
      error: accessError,
    } = await admin.rpc(
      'usuario_tem_acesso',
      {
        p_usuario_id: user.id,
      },
    )

    if (
      accessError &&
      accessError.code !== 'PGRST202'
    ) {
      return json(
        {
          error:
            'Não foi possível validar seu acesso.',
        },
        503,
      )
    }

    if (!accessError && !hasAccess) {
      return json(
        {
          error:
            'Seu período de acesso expirou.',
        },
        403,
      )
    }

    /*
     * 5. Confirma:
     *    - concurso
     *    - prova
     *    - conteúdo programático
     */
    const [
      { data: contest },
      { data: exam },
      { data: catalogEntry },
    ] = await Promise.all([
      admin
        .from('concursos')
        .select('id, banca')
        .eq('id', input.concurso_id)
        .maybeSingle(),

      admin
        .from('provas')
        .select('id')
        .eq('id', input.prova_id)
        .eq(
          'concurso_id',
          input.concurso_id,
        )
        .maybeSingle(),

      admin
        .from('conteudo_programatico')
        .select('id')
        .eq(
          'concurso_id',
          input.concurso_id,
        )
        .eq(
          'prova_id',
          input.prova_id,
        )
        .eq(
          'disciplina',
          input.disciplina,
        )
        .eq(
          'assunto',
          input.assunto,
        )
        .eq('ativo', true)
        .limit(1)
        .maybeSingle(),
    ])

    if (!contest) {
      return json(
        {
          error:
            'Concurso não encontrado.',
        },
        400,
      )
    }

    if (!exam) {
      return json(
        {
          error:
            'A prova não pertence ao concurso selecionado.',
        },
        400,
      )
    }

    if (!catalogEntry) {
      return json(
        {
          error:
            'A disciplina e o assunto não pertencem ao conteúdo programático da prova.',
        },
        400,
      )
    }

    /*
     * 6. A banca recebida precisa ser a banca
     *    cadastrada para o concurso.
     */
    if (
      !contest.banca?.trim() ||
      contest.banca.trim() !== input.banca
    ) {
      return json(
        {
          error:
            'A banca não corresponde ao concurso selecionado.',
        },
        400,
      )
    }

    /*
     * 7. Rate limit
     */
    const {
      data: allowed,
      error: limitError,
    } = await admin.rpc(
      'consumir_limite_integracao',
      {
        p_usuario_id: user.id,
        p_chave: 'gerar-questoes',
        p_limite: 10,
        p_janela_segundos: 600,
      },
    )

    if (limitError) {
      return json(
        {
          error:
            'Controle de segurança indisponível.',
        },
        503,
      )
    }

    if (!allowed) {
      return json(
        {
          error:
            'Muitas gerações solicitadas. Aguarde alguns minutos.',
        },
        429,
      )
    }

    /*
     * 8. Geração pelo fluxo RAG compartilhado com /questoes/gerar.
     *    O fluxo aplica o contexto RAG, o perfil DNA aprovado
     *    (quando existir) e a persistência auditada.
     */
    const sessionId = crypto.randomUUID()

    const outcome = await generateStudyQuestionAction({
      concurso_id: input.concurso_id,
      prova_id: input.prova_id,
      disciplina: input.disciplina,
      assunto: input.assunto,
      subassunto: '',
      quantidade: input.quantidade,
      dificuldade: input.dificuldade === 'Fácil' ? 'facil' : input.dificuldade === 'Difícil' ? 'dificil' : 'media',
    })

    if (!outcome.ok) {
      const failure = studyFlowErrorResponses[outcome.code]
      return json({ error: failure.message }, failure.status)
    }

    /*
     * 9. Resposta para o frontend (formato legado)
     */
    return json(buildLegacyGenerationResponse({
      batch: outcome.batch,
      sessionId,
      userId: user.id,
      filtros: input,
    }))
  } catch (error) {
    console.error(
      '[AI] Erro na geração de questões:',
      error,
    )

    return json(
      {
        error:
          error instanceof Error
            ? error.message
            : 'Não foi possível processar a geração.',
      },
      500,
    )
  }
}
