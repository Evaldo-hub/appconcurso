import assert from 'node:assert/strict'
import { describe, it } from 'node:test'
import type { StudyQuestionBatchResult, SafeStudyQuestion } from '@/lib/study/generate-study-question'
import { buildLegacyGenerationResponse, studyFlowErrorResponses } from './legacy-generation-response'

const question = (questao_id: number, status: 'created' | 'duplicate'): SafeStudyQuestion => ({
  attempt: 1, questao_id, status, disciplina: 'Português', assunto: 'Crase', subassunto: null,
  banca: 'FGV', dificuldade: 'media', enunciado: 'Enunciado', alternativas: { A: 'a', B: 'b', C: 'c', D: 'd', E: 'e' },
})

const batch = (overrides: Partial<StudyQuestionBatchResult>): StudyQuestionBatchResult => ({
  status: 'complete', requestedQuantity: 5, generatedCount: 5, attempts: 6, questions: [], duplicates: 0,
  rejected: 0, stoppedReason: null, ...overrides,
})

describe('buildLegacyGenerationResponse', () => {
  it('conta cadastradas, duplicadas e rejeitadas separadamente', () => {
    const response = buildLegacyGenerationResponse({
      batch: batch({ questions: [question(10, 'created'), question(11, 'duplicate')], duplicates: 1, rejected: 2, attempts: 5 }),
      sessionId: 's1', userId: 'u1', filtros: { concurso_id: 1 },
    })
    assert.equal(response.cadastradas, 1)
    assert.equal(response.duplicadas, 1)
    assert.equal(response.erros, 2)
    assert.equal(response.total_analisadas, 5)
    assert.deepEqual(response.questao_ids, [10, 11])
    assert.equal(response.gravado_no_banco, true)
    assert.equal(response.sucesso, true)
  })

  it('marca sucesso falso e não grava quando o lote fica parcial sem cadastros', () => {
    const response = buildLegacyGenerationResponse({
      batch: batch({ status: 'partial', questions: [], generatedCount: 0, rejected: 5 }),
      sessionId: 's1', userId: 'u1', filtros: {},
    })
    assert.equal(response.sucesso, false)
    assert.equal(response.gravado_no_banco, false)
    assert.equal(response.validacao, null)
  })
})

describe('studyFlowErrorResponses', () => {
  it('mapeia cada código de erro do fluxo RAG para um status HTTP', () => {
    assert.equal(studyFlowErrorResponses.AUTH_REQUIRED.status, 401)
    assert.equal(studyFlowErrorResponses.INVALID_RAG_SELECTION.status, 400)
    assert.equal(studyFlowErrorResponses.NO_RAG_CONTEXT.status, 422)
    assert.equal(studyFlowErrorResponses.PERSISTENCE_FAILED.status, 500)
  })
})
