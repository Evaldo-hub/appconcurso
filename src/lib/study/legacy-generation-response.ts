import type { StudyFlowErrorCode, StudyQuestionBatchResult } from '@/lib/study/generate-study-question'

export const studyFlowErrorResponses: Record<StudyFlowErrorCode, { message: string; status: number }> = {
  AUTH_REQUIRED: { message: 'Sessão inválida ou expirada.', status: 401 },
  INVALID_RAG_SELECTION: { message: 'A disciplina e o assunto não pertencem ao conteúdo programático da prova.', status: 400 },
  INVALID_QUANTITY: { message: 'A quantidade deve ser 1, 5 ou 10.', status: 400 },
  NO_RAG_CONTEXT: { message: 'Não há material RAG disponível para este conteúdo.', status: 422 },
  GENERATION_FAILED: { message: 'Não foi possível gerar as questões.', status: 502 },
  SEMANTIC_REJECTED: { message: 'As questões geradas foram rejeitadas na validação.', status: 422 },
  PERSISTENCE_FAILED: { message: 'Não foi possível salvar as questões.', status: 500 },
}

export function buildLegacyGenerationResponse({
  batch,
  sessionId,
  userId,
  filtros,
}: {
  batch: StudyQuestionBatchResult
  sessionId: string
  userId: string
  filtros: Record<string, unknown>
}) {
  const cadastradas = batch.questions.filter((question) => question.status === 'created').length
  const duplicadas = batch.duplicates
  const erros = batch.rejected

  return {
    sucesso: batch.status === 'complete',
    total_analisadas: batch.attempts,
    cadastradas,
    duplicadas,
    erros,
    resposta:
      `${cadastradas} questão(ões) cadastrada(s), ` +
      `${duplicadas} duplicada(s) e ` +
      `${erros} rejeitada(s).`,
    session_id: sessionId,
    usuario_id: userId,
    origem: 'rag',
    gravado_no_banco: cadastradas > 0,
    questao_ids: batch.questions.map((question) => question.questao_id),
    questoes: batch.questions,
    validacao: null,
    resultados: [],
    filtros,
  }
}
