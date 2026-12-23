import assert from 'node:assert/strict'
import test from 'node:test'
import { MAX_CONFLICT_REVIEW_PAGE, parseConflictReviewQuery } from './documental-conflict-review-query'

const conflictId = '44444444-4444-4444-8444-444444444444'

test('preserva página e conflito válidos e usa página inicial apenas quando ausente', () => {
  assert.deepEqual(parseConflictReviewQuery({}), { success: true, page: 1, conflictId: undefined })
  assert.deepEqual(parseConflictReviewQuery({ pagina: '10', conflito: conflictId }), {
    success: true, page: 10, conflictId,
  })
  assert.deepEqual(parseConflictReviewQuery({ pagina: String(MAX_CONFLICT_REVIEW_PAGE) }), {
    success: true, page: MAX_CONFLICT_REVIEW_PAGE, conflictId: undefined,
  })
})

test('rejeita parâmetros fornecidos inválidos, inclusive duplicados e limites', () => {
  for (const pagina of ['', '0', '-1', '1.5', '1e2', ' 1', '20002', ['1', '2']]) {
    assert.deepEqual(parseConflictReviewQuery({ pagina }), { success: false })
  }
  for (const conflito of ['', 'invalid', [conflictId, conflictId]]) {
    assert.deepEqual(parseConflictReviewQuery({ pagina: '3', conflito }), { success: false })
  }
})
