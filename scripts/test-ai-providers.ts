import { loadEnvConfig } from '@next/env'
import { generateWithGemini } from '../src/lib/ai/gemini'
import { generateWithGroq } from '../src/lib/ai/groq'

loadEnvConfig(process.cwd())

const prompt = (provider: string) =>
  `Responda somente JSON válido, sem Markdown: {"ok":true,"provider":"${provider}"}`

async function testGemini() {
  const started = Date.now()
  let metadata: { model?: string; status?: number } = {}

  try {
    const response = await generateWithGemini({
      prompt: prompt('gemini'),
      temperature: 0,
      maxOutputTokens: 128,
      responseFormat: 'json',
      fallbackPolicy: 'forbid',
      onMetadata: (value) => {
        metadata = value
      },
    })

    let valid = false
    try {
      const parsed = JSON.parse(response)
      valid = parsed?.ok === true && parsed?.provider === 'gemini'
    } catch {}

    console.log(JSON.stringify({
      provider: 'Gemini',
      resultado: valid ? 'APROVADO' : 'RESPOSTA_INVALIDA',
      modelo: metadata.model,
      httpStatus: metadata.status,
      jsonValido: valid,
      duracaoMs: Date.now() - started,
    }))

    return valid
  } catch (error) {
    const e = error as Error & {
      effectiveModel?: string
      attempts?: number
      httpStatus?: number
    }

    console.log(JSON.stringify({
      provider: 'Gemini',
      resultado: 'FALHA',
      modelo: metadata.model ?? e.effectiveModel,
      httpStatus: metadata.status ?? e.httpStatus,
      tentativas: e.attempts,
      erro: e.message,
      duracaoMs: Date.now() - started,
    }))

    return false
  }
}

async function testGroq() {
  const started = Date.now()
  let metadata: { status?: number; finishReason?: string } = {}

  try {
    const response = await generateWithGroq({
      prompt: prompt('groq'),
      temperature: 0,
      maxOutputTokens: 128,
      responseFormat: 'json',
      onMetadata: (value) => {
        metadata = value
      },
    })

    let valid = false
    try {
      const parsed = JSON.parse(response)
      valid = parsed?.ok === true && parsed?.provider === 'groq'
    } catch {}

    console.log(JSON.stringify({
      provider: 'Groq',
      resultado: valid ? 'APROVADO' : 'RESPOSTA_INVALIDA',
      modelo: process.env.GROQ_MODEL?.trim() || 'openai/gpt-oss-120b',
      httpStatus: metadata.status,
      finishReason: metadata.finishReason,
      jsonValido: valid,
      duracaoMs: Date.now() - started,
    }))

    return valid
  } catch (error) {
    const e = error as Error & {
      details?: {
        model?: string
        httpStatus?: number
        retryable?: boolean
      }
    }

    console.log(JSON.stringify({
      provider: 'Groq',
      resultado: 'FALHA',
      modelo: e.details?.model,
      httpStatus: metadata.status ?? e.details?.httpStatus,
      erro: e.message,
      retryable: e.details?.retryable,
      duracaoMs: Date.now() - started,
    }))

    return false
  }
}

async function main() {
  console.log('=== TESTE REAL DOS PROVEDORES ===')
  console.log('Supabase: não utilizado')
  console.log('Worker histórico: não utilizado')

  const geminiOk = await testGemini()
  const groqOk = await testGroq()

  console.log('\n=== RESULTADO FINAL ===')
  console.log(`Gemini: ${geminiOk ? 'APROVADO' : 'FALHOU'}`)
  console.log(`Groq: ${groqOk ? 'APROVADO' : 'FALHOU'}`)

  if (!geminiOk || !groqOk) process.exitCode = 1
}

main().catch(() => {
  console.error('Falha inesperada na execução do diagnóstico.')
  process.exitCode = 1
})
