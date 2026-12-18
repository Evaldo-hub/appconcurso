import assert from 'node:assert/strict'
import test from 'node:test'
import { RagMaterialRegistrationError, type RagMaterialInsert, type RagMaterialRegistrationRepository } from './admin-material'
import { createGitHubMaterialFileChecker, createGitHubMaterialWriter, RagGitHubRequestError } from './github-loader'
import {
  buildRagUploadPath,
  isRagUploadFile,
  MAX_RAG_UPLOAD_BYTES,
  ragMaterialUploadMetadataSchema,
  RagMaterialUploadError,
  uploadAndRegisterRagMaterial,
  validateRagUploadFileName,
  type RagMaterialUploadDependencies,
  type RagUploadFile,
} from './admin-material-upload'

const rawMetadata = {
  titulo: 'Material de revisão', prova_id: '', disciplina: 'Direito Constitucional', assunto: '', subassunto: '', categoria: 'documentos_gerais', categoria_documental: 'NORMA_OFICIAL',
} as const
const metadata = ragMaterialUploadMetadataSchema.parse(rawMetadata)

test('upload exige categoria documental válida no servidor', () => {
  const { categoria_documental: _category, ...withoutCategory } = rawMetadata
  assert.equal(_category, 'NORMA_OFICIAL')
  assert.equal(ragMaterialUploadMetadataSchema.safeParse(withoutCategory).success, false)
  assert.equal(ragMaterialUploadMetadataSchema.safeParse({ ...rawMetadata, categoria_documental: 'INVALIDA' }).success, false)
  assert.equal(ragMaterialUploadMetadataSchema.parse({ ...rawMetadata, categoria_documental: 'EDITAL' }).categoria_documental, 'EDITAL')
})

function file(name: string, content: string | Uint8Array, type: string): RagUploadFile {
  const bytes = typeof content === 'string' ? new TextEncoder().encode(content) : content
  return { name, type, size: bytes.byteLength, arrayBuffer: async () => bytes.buffer.slice(bytes.byteOffset, bytes.byteOffset + bytes.byteLength) as ArrayBuffer }
}

test('identifica arquivos de FormData pela interface File sem depender de instanceof', () => {
  const candidate = file('material.pdf', '%PDF-1.7', 'application/pdf')
  assert.equal(isRagUploadFile(candidate), true)
  assert.equal(isRagUploadFile('material.pdf'), false)
  assert.equal(isRagUploadFile(null), false)
})

function fixture(options: { duplicate?: boolean; githubExists?: boolean; githubFails?: boolean; insertFails?: boolean; examValid?: boolean } = {}) {
  const inserted: RagMaterialInsert[] = []
  const githubWrites: Array<{ path: string; bytes: Uint8Array; message: string }> = []
  const registration: RagMaterialRegistrationRepository = {
    contestExists: async () => true,
    examBelongsToContest: async () => options.examValid ?? true,
    disciplineBelongsToSelection: async () => true,
    subjectBelongsToSelection: async () => true,
    duplicateExists: async () => options.duplicate ?? false,
    insertMaterial: async (value) => {
      if (options.insertFails) throw new Error('db unavailable')
      inserted.push(value)
      return { id: 17 }
    },
  }
  const dependencies: RagMaterialUploadDependencies = {
    uploadId: 'upload-test-id',
    registration,
    loadContestContext: async () => ({ organization: 'TRT8', year: 2022 }),
    github: {
      fileExists: async () => ({ exists: options.githubExists ?? false, status: options.githubExists ? 200 : 404, requestId: 'request-preflight' }),
      createFile: async (path, bytes, message) => {
        if (options.githubFails) throw new Error('github unavailable')
        githubWrites.push({ path, bytes, message })
        return { status: 201, requestId: 'request-put' }
      },
    },
  }
  return { dependencies, inserted, githubWrites }
}

async function expectUploadError(promise: Promise<unknown>, code: RagMaterialUploadError['code']) {
  await assert.rejects(promise, (error) => error instanceof RagMaterialUploadError && error.code === code)
}

test('PDF válido realiza uma escrita GitHub e um insert de material, sem operações RAG', async () => {
  const state = fixture()
  const result = await uploadAndRegisterRagMaterial(state.dependencies, 7, metadata, file('Revisão.pdf', '%PDF-1.7\nbody', 'application/pdf'))
  assert.deepEqual(result, { materialId: 17, githubPath: 'concursos/trt8/2022/documentos_gerais/Revisão.pdf' })
  assert.equal(state.githubWrites.length, 1)
  assert.equal(state.inserted.length, 1)
  assert.equal(state.inserted[0]?.arquivo_origem, 'Revisão.pdf')
  assert.equal(state.inserted[0]?.categoria_documental, 'NORMA_OFICIAL')
  assert.deepEqual(Object.keys(state.dependencies).sort(), ['github', 'loadContestContext', 'registration', 'uploadId'])
})

test('aceita nomes oficiais com vírgula sem ampliar a política de caracteres', () => {
  for (const name of [
    'LEI Nº 9.784 , DE 29 DE JANEIRO DE 1999.pdf',
    'LEI Nº 8.112, DE 11 DE DEZEMBRO DE 1990.pdf',
    'DECRETO-LEI Nº 5.452, DE 1º DE MAIO DE 1943.pdf',
    'CONSTITUICAO 1988.pdf',
  ]) {
    assert.deepEqual(validateRagUploadFileName(name), { fileName: name, fileType: 'pdf' })
  }
})

test('continua rejeitando traversal, separadores e NUL no nome do arquivo', () => {
  for (const name of ['../arquivo.pdf', '..\\arquivo.pdf', 'pasta/arquivo.pdf', 'pasta\\arquivo.pdf', 'arquivo\0.pdf']) {
    assert.throws(() => validateRagUploadFileName(name), (error) => error instanceof RagMaterialUploadError && error.code === 'INVALID_FILE')
  }
})

test('aceita PDF no limite funcional de 25 MiB', async () => {
  assert.equal(MAX_RAG_UPLOAD_BYTES, 25 * 1024 * 1024)
  const bytes = new Uint8Array(MAX_RAG_UPLOAD_BYTES)
  bytes.set(new TextEncoder().encode('%PDF-'))
  const state = fixture()
  await uploadAndRegisterRagMaterial(state.dependencies, 7, metadata, file('limite.pdf', bytes, 'application/pdf'))
  assert.equal(state.githubWrites.length, 1)
  assert.equal(state.inserted.length, 1)
})

test('rejeita PDF acima de 25 MiB antes de ler ou chamar o GitHub', async () => {
  let arrayBufferCalled = false
  const state = fixture()
  const oversized: RagUploadFile = {
    name: 'acima-do-limite.pdf',
    type: 'application/pdf',
    size: MAX_RAG_UPLOAD_BYTES + 1,
    async arrayBuffer() {
      arrayBufferCalled = true
      return new ArrayBuffer(0)
    },
  }
  await expectUploadError(uploadAndRegisterRagMaterial(state.dependencies, 7, metadata, oversized), 'FILE_TOO_LARGE')
  assert.equal(arrayBufferCalled, false)
  assert.equal(state.githubWrites.length, 0)
  assert.equal(state.inserted.length, 0)
})

test('PDF falso, extensão inválida e arquivo grande falham antes de qualquer escrita', async () => {
  for (const invalid of [
    file('arquivo.pdf', 'não é PDF', 'application/pdf'),
    file('arquivo.exe', 'binário', 'application/octet-stream'),
    { name: 'grande.pdf', type: 'application/pdf', size: MAX_RAG_UPLOAD_BYTES + 1, arrayBuffer: async () => { throw new Error('não deveria ler') } } satisfies RagUploadFile,
  ]) {
    const state = fixture()
    await expectUploadError(uploadAndRegisterRagMaterial(state.dependencies, 7, metadata, invalid), invalid.size > MAX_RAG_UPLOAD_BYTES ? 'FILE_TOO_LARGE' : 'INVALID_FILE')
    assert.equal(state.githubWrites.length, 0)
    assert.equal(state.inserted.length, 0)
  }
})

test('rejeita traversal no filename e preserva Unicode legítimo no path determinístico', async () => {
  const rejected = fixture()
  await expectUploadError(uploadAndRegisterRagMaterial(rejected.dependencies, 7, metadata, file('../../arquivo.pdf', '%PDF-', 'application/pdf')), 'INVALID_FILE')
  assert.equal(rejected.githubWrites.length, 0)
  assert.equal(buildRagUploadPath({ organization: 'TRT8', year: 2022 }, 'documentos_gerais', 'Constituição Federal — Revisão.pdf'), 'concursos/trt8/2022/documentos_gerais/Constituição Federal — Revisão.pdf')
})

test('duplicidade no banco e prova cross-concurso impedem consulta/escrita GitHub e insert', async () => {
  const duplicate = fixture({ duplicate: true })
  await assert.rejects(uploadAndRegisterRagMaterial(duplicate.dependencies, 7, metadata, file('novo.pdf', '%PDF-', 'application/pdf')), (error) => error instanceof RagMaterialRegistrationError && error.code === 'DUPLICATE')
  assert.equal(duplicate.githubWrites.length, 0)
  assert.equal(duplicate.inserted.length, 0)

  const cross = fixture({ examValid: false })
  const withExam = ragMaterialUploadMetadataSchema.parse({ ...rawMetadata, prova_id: '999' })
  await assert.rejects(uploadAndRegisterRagMaterial(cross.dependencies, 7, withExam, file('novo.pdf', '%PDF-', 'application/pdf')), (error) => error instanceof RagMaterialRegistrationError && error.code === 'INVALID_EXAM')
  assert.equal(cross.githubWrites.length, 0)
  assert.equal(cross.inserted.length, 0)
})

test('assunto inválido impede envio ao GitHub e cadastro do material', async () => {
  const state = fixture()
  state.dependencies.registration.subjectBelongsToSelection = async () => false
  const selected = ragMaterialUploadMetadataSchema.parse({ ...rawMetadata, assunto: 'Outro assunto' })
  await assert.rejects(uploadAndRegisterRagMaterial(state.dependencies, 7, selected, file('novo.pdf', '%PDF-', 'application/pdf')), (error) => error instanceof RagMaterialRegistrationError && error.code === 'INVALID_SUBJECT')
  assert.equal(state.githubWrites.length, 0)
  assert.equal(state.inserted.length, 0)
})

test('conflito GitHub não sobrescreve e não cadastra metadado', async () => {
  const state = fixture({ githubExists: true })
  await expectUploadError(uploadAndRegisterRagMaterial(state.dependencies, 7, metadata, file('novo.pdf', '%PDF-', 'application/pdf')), 'GITHUB_CONFLICT')
  assert.equal(state.githubWrites.length, 0)
  assert.equal(state.inserted.length, 0)
})

test('falha GitHub impede insert no banco', async () => {
  const state = fixture({ githubFails: true })
  await expectUploadError(uploadAndRegisterRagMaterial(state.dependencies, 7, metadata, file('novo.pdf', '%PDF-', 'application/pdf')), 'GITHUB_FAILURE')
  assert.equal(state.inserted.length, 0)
})

test('falha de banco após upload retorna estado parcial e path, sem rollback remoto', async () => {
  const state = fixture({ insertFails: true })
  const promise = uploadAndRegisterRagMaterial(state.dependencies, 7, metadata, file('Constituição Federal — Revisão.pdf', '%PDF-', 'application/pdf'))
  await assert.rejects(promise, (error) => error instanceof RagMaterialUploadError
    && error.code === 'FILE_UPLOADED_METADATA_FAILED'
    && error.githubPath === 'concursos/trt8/2022/documentos_gerais/Constituição Federal — Revisão.pdf')
  assert.equal(state.githubWrites.length, 1)
  assert.equal(state.inserted.length, 0)
})

test('TXT/MD rejeitam conteúdo vazio, MIME incompatível e binário com NUL excessivo', async () => {
  for (const invalid of [file('vazio.txt', '', 'text/plain'), file('texto.txt', 'texto', 'application/pdf'), file('binario.md', new Uint8Array(20).fill(0), 'application/octet-stream')]) {
    const state = fixture()
    await expectUploadError(uploadAndRegisterRagMaterial(state.dependencies, 7, metadata, invalid), 'INVALID_FILE')
    assert.equal(state.githubWrites.length, 0)
  }
})

test('input de upload não aceita github_path nem tipo_fonte vindos do browser', () => {
  const parsed = ragMaterialUploadMetadataSchema.parse({ ...rawMetadata, github_path: 'arbitrario', tipo_fonte: 'url' })
  assert.equal('github_path' in parsed, false)
  assert.equal('tipo_fonte' in parsed, false)
})

test('writer GitHub usa Contents API, branch oficial e token somente no header', async () => {
  const requests: Array<{ url: string; init?: RequestInit }> = []
  const fetchMock = async (input: string | URL | Request, init?: RequestInit) => {
    requests.push({ url: String(input), init })
    return new Response(init?.method === 'PUT' ? '{}' : '', { status: init?.method === 'PUT' ? 201 : 404 })
  }
  const writer = createGitHubMaterialWriter({ owner: 'owner', repository: 'repo', ref: 'main', token: 'secret-token' }, fetchMock as typeof fetch)
  assert.deepEqual(await writer.fileExists('concursos/trt8/2022/documentos_gerais/Revisão.pdf'), { exists: false, status: 404, requestId: null })
  await writer.createFile('concursos/trt8/2022/documentos_gerais/Revisão.pdf', new TextEncoder().encode('%PDF-'), 'Add RAG material: Revisão.pdf')
  assert.equal(requests.length, 2)
  assert.equal(requests.every((request) => !request.url.includes('secret-token')), true)
  const body = JSON.parse(String(requests[1]?.init?.body)) as { branch: string; message: string; content: string }
  assert.equal(body.branch, 'main')
  assert.equal(body.message, 'Add RAG material: Revisão.pdf')
  assert.equal(body.content, Buffer.from('%PDF-').toString('base64'))
})

test('writer GitHub nunca transforma conflito em sobrescrita nem expõe token no erro', async () => {
  let calls = 0
  const writer = createGitHubMaterialWriter({ owner: 'owner', repository: 'repo', ref: 'main', token: 'secret-token' }, (async () => {
    calls += 1
    return new Response('{}', { status: 422 })
  }) as typeof fetch)
  await assert.rejects(writer.createFile('concursos/trt8/2022/edital/novo.pdf', new Uint8Array([1]), 'Add RAG material: novo.pdf'), (error) => error instanceof Error && !error.message.includes('secret-token'))
  assert.equal(calls, 1)
})

test('token ausente falha fechado antes de qualquer chamada de escrita', async () => {
  let fetchCalls = 0
  const writer = createGitHubMaterialWriter({ owner: 'owner', repository: 'repo', ref: 'main' }, (async () => {
    fetchCalls += 1
    return new Response('{}', { status: 201 })
  }) as typeof fetch)
  await assert.rejects(
    writer.createFile('concursos/trt8/2022/edital/novo.pdf', new Uint8Array([1]), 'Add RAG material: novo.pdf'),
    (error) => error instanceof Error && error.message === 'Credencial de escrita GitHub não configurada no servidor.',
  )
  assert.equal(fetchCalls, 0)
})

test('writer converte HTTP 401, 403, 404, 409 e 422 em erros estruturados e sanitizados', async () => {
  const fakeToken = 'github_pat_FAKE_TEST_ONLY'
  const expected = new Map([
    [401, 'RAG_GITHUB_AUTH_FAILED'],
    [403, 'RAG_GITHUB_PERMISSION_DENIED'],
    [404, 'RAG_GITHUB_REPOSITORY_OR_REF_NOT_FOUND'],
    [409, 'RAG_GITHUB_CONFLICT'],
    [422, 'RAG_GITHUB_VALIDATION_FAILED'],
  ])
  for (const [status, code] of expected) {
    const body = JSON.stringify({ message: `GitHub status ${status}; Authorization: Bearer ${fakeToken}`, documentation_url: 'https://docs.github.test/rest' })
    const writer = createGitHubMaterialWriter(
      { owner: 'owner', repository: 'repo', ref: 'main', token: fakeToken },
      (async () => new Response(body, { status, statusText: 'Rejected' })) as typeof fetch,
    )
    await assert.rejects(
      writer.createFile('concursos/trt8/2022/edital/novo.pdf', new Uint8Array([1]), 'Add RAG material: novo.pdf'),
      (error) => error instanceof RagGitHubRequestError
        && error.status === status
        && error.code === code
        && error.githubMessage === `GitHub status ${status}; Authorization: Bearer [REDACTED]`
        && error.documentationUrl === 'https://docs.github.test/rest',
    )
  }
})

test('boundary de upload registra falha GitHub sem token, Authorization ou conteúdo do arquivo', async () => {
  const fakeToken = 'github_pat_FAKE_TEST_ONLY'
  const secretContent = 'PDF_SECRET_CONTENT'
  const logs: unknown[][] = []
  const originalConsoleError = console.error
  console.error = (...values: unknown[]) => { logs.push(values) }
  try {
    const state = fixture()
    state.dependencies.github.createFile = async () => {
      throw new RagGitHubRequestError(
        'RAG_GITHUB_PERMISSION_DENIED',
        403,
        `Authorization: Bearer ${fakeToken}`,
        null,
        'upload',
        'GITHUB_UPLOAD_REJECTED',
        'Forbidden',
        'request-id',
      )
    }
    await expectUploadError(
      uploadAndRegisterRagMaterial(state.dependencies, 7, metadata, file('seguro.pdf', `%PDF-${secretContent}`, 'application/pdf')),
      'RAG_GITHUB_PERMISSION_DENIED',
    )
  } finally {
    console.error = originalConsoleError
  }
  assert.equal(logs.length, 1)
  const serializedLogs = JSON.stringify(logs)
  assert.match(serializedLogs, /\[RAG_UPLOAD\]\[ERROR\]/)
  assert.match(serializedLogs, /concursos\/trt8\/2022\/documentos_gerais\/seguro\.pdf/)
  assert.equal(serializedLogs.includes(fakeToken), false)
  assert.equal(serializedLogs.includes('Authorization'), false)
  assert.equal(serializedLogs.includes(secretContent), false)
})

test('falha de rede antes de Response preserva estágio, mensagem sanitizada e cause code', async () => {
  const token = 'github_pat_FAKE_TEST_ONLY'
  const cause = Object.assign(new Error('socket reset'), { code: 'ECONNRESET' })
  const networkError = new TypeError(`fetch failed ${token}`, { cause })
  const writer = createGitHubMaterialWriter(
    { owner: 'owner', repository: 'repo', ref: 'main', token },
    (async () => { throw networkError }) as typeof fetch,
  )
  await assert.rejects(
    writer.fileExists('concursos/trt8/2026/documentos_gerais/CONSTITUICAO 1988.pdf'),
    (error) => error instanceof RagGitHubRequestError
      && error.stage === 'preflight'
      && error.diagnosticKind === 'GITHUB_PREFLIGHT_FAILED'
      && error.status === 0
      && error.githubMessage === 'fetch failed [REDACTED]'
      && error.causeCode === 'ECONNRESET',
  )
})

test('arquivo válido de aproximadamente 2,8 MiB passa pelo limite e preserva persistência', async () => {
  const bytes = new Uint8Array(2_938_989)
  bytes.set(new TextEncoder().encode('%PDF-'))
  const state = fixture()
  await uploadAndRegisterRagMaterial(state.dependencies, 7, metadata, file('CONSTITUICAO 1988.pdf', bytes, 'application/pdf'))
  assert.equal(state.githubWrites.length, 1)
  assert.equal(state.inserted.length, 1)
})

test('checker GitHub aceita somente HTTP 200 com metadata type=file', async () => {
  const checker = createGitHubMaterialFileChecker(
    { owner: 'owner', repository: 'repo', ref: 'main', token: 'github_pat_FAKE_TEST_ONLY' },
    (async () => new Response(JSON.stringify({ type: 'file' }), { status: 200 })) as typeof fetch,
  )
  assert.deepEqual(await checker.checkFile('concursos/trt8/2022/arquivo.pdf'), { exists: true, type: 'file' })
})

test('checker GitHub distingue 404 e preserva metadata de diretório', async () => {
  const config = { owner: 'owner', repository: 'repo', ref: 'main', token: 'github_pat_FAKE_TEST_ONLY' }
  const missing = createGitHubMaterialFileChecker(config, (async () => new Response('{}', { status: 404 })) as typeof fetch)
  assert.deepEqual(await missing.checkFile('concursos/trt8/2022/ausente.pdf'), { exists: false, type: null })
  const directory = createGitHubMaterialFileChecker(config, (async () => new Response(JSON.stringify({ type: 'dir' }), { status: 200 })) as typeof fetch)
  assert.deepEqual(await directory.checkFile('concursos/trt8/2022/documentos_gerais'), { exists: true, type: 'dir' })
})

test('checker GitHub falha fechado e sanitizado em 401, 403, 500 e token ausente', async () => {
  const token = 'github_pat_FAKE_TEST_ONLY'
  for (const status of [401, 403, 500]) {
    let calls = 0
    const checker = createGitHubMaterialFileChecker(
      { owner: 'owner', repository: 'repo', ref: 'main', token },
      (async () => { calls += 1; return new Response(`Authorization: Bearer ${token}`, { status }) }) as typeof fetch,
    )
    await assert.rejects(checker.checkFile('concursos/trt8/2022/arquivo.pdf'), (error) => error instanceof Error
      && error.message === 'Não foi possível validar o arquivo no GitHub.'
      && !error.message.includes(token)
      && !error.message.includes('Authorization'))
    assert.equal(calls, 1)
  }

  let calls = 0
  const withoutToken = createGitHubMaterialFileChecker(
    { owner: 'owner', repository: 'repo', ref: 'main' },
    (async () => { calls += 1; return new Response('{}', { status: 200 }) }) as typeof fetch,
  )
  await assert.rejects(withoutToken.checkFile('concursos/trt8/2022/arquivo.pdf'), /Não foi possível validar/)
  assert.equal(calls, 0)
})
