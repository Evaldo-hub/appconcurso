import assert from 'node:assert/strict'
import { readFile } from 'node:fs/promises'
import test from 'node:test'
import { loadAuthorizedCatalog, readAllPages } from './load-catalog'

test('consulta somente concursos autorizados e carrega detalhes de cada um', async () => {
  const loaded: number[] = []
  const contests = [
    { id: 1, name: 'SEDUC', year: 2026, board: 'Banca' },
    { id: 2, name: 'Outro', year: 2026, board: 'Banca' },
  ]
  const result = await loadAuthorizedCatalog({
    listAuthorizedContests: async () => contests,
    loadContest: async (id) => {
      loaded.push(id)
      return { exams: [{ id: id * 10, contestId: id, code: '', name: 'Prova', role: null, specialty: null }], taxonomy: [] }
    },
  })
  assert.deepEqual(loaded, [1, 2])
  assert.deepEqual(result.contests, contests)
  assert.deepEqual(result.exams.map((exam) => exam.contestId), [1, 2])
})

test('nenhum detalhe é carregado se a listagem de acesso falhar ou estiver vazia', async () => {
  let calls = 0
  const loadContest = async () => { calls++; return { exams: [], taxonomy: [] } }
  await assert.rejects(() => loadAuthorizedCatalog({ listAuthorizedContests: async () => { throw new Error('RPC') }, loadContest }), /RPC/)
  assert.deepEqual(await loadAuthorizedCatalog({ listAuthorizedContests: async () => [], loadContest }), { contests: [], exams: [], taxonomy: [] })
  assert.equal(calls, 0)
})

test('paginação retorna todos os 1307 vínculos mesmo com limite inferior ao solicitado', async () => {
  const rows = Array.from({ length: 1307 }, (_, index) => index)
  const result = await readAllPages(async (start, end) => rows.slice(start, Math.min(end + 1, start + 300)))
  assert.deepEqual(result, rows)
})

test('catálogo usa autorização do usuário e catálogo normalizado sem slug fixo', async () => {
  const code = await readFile('src/lib/contest-catalog/queries.ts', 'utf8')
  const adapter = await readFile('src/lib/study/rag-selection-catalog.ts', 'utf8')
  assert.match(code, /userClient\.auth\.getUser\(\)/)
  assert.match(code, /userClient\.rpc\('listar_concursos_autorizados'\)/)
  assert.match(code, /from\('prova_conteudos'\)/)
  assert.match(code, /from\('conteudos_catalogo'\)/)
  assert.doesNotMatch(code, /from\('conteudo_programatico'\)|materiais_concurso|rag_ingestoes|documents/)
  assert.match(adapter, /loadAuthorizedNormalizedCatalog\(\)/)
  assert.doesNotMatch(adapter, /trt8-2026/)
})
