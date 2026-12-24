import assert from 'node:assert/strict'
import test from 'node:test'
import { buildBoardProfilePromptSection, pickApprovedBoardProfile, type ApprovedBoardProfileRow } from './generation-profile'

const metrics = {
  quantidade_questoes: 40,
  palavras_enunciado: { total: 4000, minimo: 20, maximo: 90, media: 100 },
  enunciados_com_interrogacao: 12,
  distribuicao_gabaritos: ['A', 'B', 'C', 'D', 'E'].map((alternativa) => ({ alternativa, quantidade: 8 })),
}

const row = (overrides: Partial<ApprovedBoardProfileRow> = {}): ApprovedBoardProfileRow => ({
  id: '11111111-1111-4111-8111-111111111111',
  banca: 'FGV',
  disciplina: 'Direito Administrativo',
  area_cargo: 'Jurídica',
  versao: 1,
  perfil: metrics,
  ...overrides,
})

const scope = { banca: 'FGV', disciplina: 'Direito Administrativo', area_cargo: 'Jurídica' }

test('selects an approved profile whose banca, disciplina and area match ignoring case and spacing', () => {
  const profile = pickApprovedBoardProfile([row({ banca: ' fgv ', disciplina: 'direito  administrativo' })], scope)
  assert.equal(profile?.id, '11111111-1111-4111-8111-111111111111')
  assert.equal(profile?.estatisticas.quantidade_questoes, 40)
  assert.equal(profile?.estatisticas.media_palavras_enunciado, 100)
})

test('returns null when no profile matches the scope, preserving the fallback path', () => {
  assert.equal(pickApprovedBoardProfile([row({ banca: 'CESPE' })], scope), null)
  assert.equal(pickApprovedBoardProfile([row({ area_cargo: 'Administrativa' })], scope), null)
  assert.equal(pickApprovedBoardProfile([], scope), null)
})

test('uses the most recent version when several approved profiles match', () => {
  const profile = pickApprovedBoardProfile([
    row({ versao: 1, id: '11111111-1111-4111-8111-111111111111' }),
    row({ versao: 3, id: '33333333-3333-4333-8333-333333333333' }),
  ], scope)
  assert.equal(profile?.versao, 3)
})

test('discards a matching profile with invalid statistics instead of injecting it', () => {
  assert.equal(pickApprovedBoardProfile([row({ perfil: { quantidade_questoes: 'x' } })], scope), null)
})

test('prompt section is empty without a profile, so the prompt is unchanged', () => {
  assert.equal(buildBoardProfilePromptSection(null), '')
  assert.equal(buildBoardProfilePromptSection(undefined), '')
})

test('prompt section carries the statistics and forbids choosing answers to mimic frequency', () => {
  const profile = pickApprovedBoardProfile([row()], scope)
  const section = buildBoardProfilePromptSection(profile)
  assert.match(section, /versão 1, 40 questões analisadas/)
  assert.match(section, /Média de palavras por enunciado: 100\.0/)
  assert.match(section, /A=8, B=8, C=8, D=8, E=8/)
  assert.match(section, /Não escolha o gabarito para imitar a frequência histórica/)
})
