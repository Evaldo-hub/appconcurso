import assert from 'node:assert/strict'
import { readFile } from 'node:fs/promises'
import test from 'node:test'

test('consulta do painel usa somente colunas existentes no schema de materiais', async () => {
  const source = await readFile(new URL('./admin-observability.ts', import.meta.url), 'utf8')
  assert.match(source, /from\('materiais_concurso'\)\.select\('id,titulo,tipo_arquivo,github_path,concurso_id,prova_id,ativo'\)/)
  assert.doesNotMatch(source, /from\('materiais_concurso'\)\.select\([^']*tipo_fonte/)
})
