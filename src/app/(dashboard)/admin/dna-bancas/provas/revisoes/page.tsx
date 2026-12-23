import Link from 'next/link'
import { Button } from '@/components/ui/button'
import { requireAdmin } from '@/lib/supabase/require-admin'
import { MAX_CONFLICT_REVIEW_PAGE, parseConflictReviewQuery } from '@/lib/banca-dna/documental-conflict-review-query'
import { documentalConflictReviewService } from '@/lib/banca-dna/documental-conflict-review-server'
import { generateDecisionManifest, reviewDocumentalConflict, revokeHistoricalDocument } from './actions'

export const dynamic = 'force-dynamic'
const pagePath = '/admin/dna-bancas/provas/revisoes'

function sameIds(left: string[], right: string[]) {
  const normalize = (ids: string[]) => ids.map((id) => id.toLowerCase()).sort()
  return JSON.stringify(normalize(left)) === JSON.stringify(normalize(right))
}

export default async function DocumentalConflictReviewsPage({ searchParams }: {
  searchParams: Promise<Record<string, string | string[] | undefined>>
}) {
  await requireAdmin()
  const params = await searchParams
  const query = parseConflictReviewQuery(params)
  if (!query.success) return <main className="space-y-4">
    <h1 className="text-2xl font-bold">Revisão humana de conflitos documentais</h1>
    <p role="alert" className="rounded border border-destructive p-3 text-destructive">
      Parâmetro de página ou conflito inválido. Confira o endereço e tente novamente.
    </p>
    <Link className="text-sm underline" href={pagePath}>Abrir lista de conflitos</Link>
  </main>
  const currentPage = query.page
  const [conflicts, selectedConflict] = await Promise.all([
    documentalConflictReviewService.list(currentPage),
    query.conflictId ? documentalConflictReviewService.get(query.conflictId) : Promise.resolve(null),
  ])

  return <main className="space-y-6">
    <header>
      <h1 className="text-2xl font-bold">Revisão humana de conflitos documentais</h1>
      <p className="text-sm text-muted-foreground">
        Cada revisão deve classificar todas as confirmações ativas de cada questão. Conflitos globais abrangem todas
        as questões do inventário; decisões anteriores permanecem no histórico.
      </p>
    </header>
    {params.erro && <p role="alert" className="rounded border border-destructive p-3 text-destructive">
      {params.erro === 'obsoleta'
        ? 'A revisão ficou obsoleta: os conflitos ou as confirmações mudaram. Os dados foram atualizados; revise e envie novamente.'
        : 'A revisão não foi concluída. Confira as classificações e justificativas; nenhum histórico anterior foi removido.'}
    </p>}
    {params.sucesso && <p role="status" className="rounded border p-3">Revisão registrada; o histórico anterior foi preservado.</p>}
    {params.revogacao === 'revogado' && <p role="status" className="rounded border p-3">
      Documento revogado; tarefas pendentes foram encerradas e a versão deixou de ser corrente.
    </p>}
    {params.revogacao === 'ja_revogado' && <p role="status" className="rounded border p-3">Este documento já foi revogado.</p>}
    {params.revogacao === 'entrada' && <p role="alert" className="rounded border border-destructive p-3 text-destructive">
      Informe um identificador de documento válido e uma justificativa.
    </p>}
    {params.revogacao === 'falha' && <p role="alert" className="rounded border border-destructive p-3 text-destructive">
      A revogação não foi concluída. Nenhuma alteração foi registrada; tente novamente.
    </p>}
    {params.manifesto === 'gerado' && <p role="status" className="rounded border p-3">
      Manifesto de decisões gerado para o inventário informado.
    </p>}
    {params.manifesto === 'entrada' && <p role="alert" className="rounded border border-destructive p-3 text-destructive">
      Informe um identificador de inventário válido (UUID).
    </p>}
    {params.manifesto === 'falha' && <p role="alert" className="rounded border border-destructive p-3 text-destructive">
      O manifesto não foi gerado. Nenhuma alteração foi registrada; verifique o inventário e tente novamente.
    </p>}
    <section className="space-y-3 rounded border p-4">
      <h2 className="text-lg font-semibold">Gerar manifesto de decisões</h2>
      <p className="text-sm text-muted-foreground">
        O manifesto é obrigatório para concluir a extração de inventários novos. Ele é recalculado a partir das decisões
        atuais do inventário; gerar novamente com o mesmo conteúdo não cria duplicidade.
      </p>
      <form action={generateDecisionManifest} className="space-y-3">
        <label className="block space-y-1 text-sm">
          Identificador do inventário (UUID)
          <input name="inventario_id" required pattern="[0-9a-fA-F-]{36}" className="w-full rounded border bg-background p-2 font-mono" />
        </label>
        <Button type="submit">Gerar manifesto</Button>
      </form>
    </section>
    <section className="space-y-3 rounded border p-4">
      <h2 className="text-lg font-semibold">Revogar documento histórico</h2>
      <p className="text-sm text-muted-foreground">
        A revogação é definitiva, exige justificativa e encerra tarefas pendentes do documento. Repetir a ação não cria novo registro.
      </p>
      <form action={revokeHistoricalDocument} className="space-y-3">
        <label className="block space-y-1 text-sm">
          Identificador do documento (UUID)
          <input name="documento_id" required pattern="[0-9a-fA-F-]{36}" className="w-full rounded border bg-background p-2 font-mono" />
        </label>
        <label className="block space-y-1 text-sm">
          Justificativa obrigatória
          <textarea name="justificativa" required minLength={1} maxLength={2000} className="w-full rounded border bg-background p-2" />
        </label>
        <Button type="submit" variant="destructive">Revogar documento</Button>
      </form>
    </section>
    {conflicts.length === 0 && <p>Nenhum conflito documental nesta página.</p>}
    <section className="space-y-3 rounded border p-4">
      <h2 className="text-lg font-semibold">Conflitos cadastrados · página {currentPage}</h2>
      <ul className="space-y-2">
        {conflicts.map((conflict) => <li key={conflict.conflito_id}>
          <Link className="underline" href={`${pagePath}?pagina=${currentPage}&conflito=${conflict.conflito_id}`}>
            {conflict.numero === null ? 'Global' : `Questão ${conflict.numero}`} · {conflict.tipo}
            {' '}· {conflict.estado === 'open' ? 'aberto' : 'resolvido'} · {conflict.descricao}
          </Link>
        </li>)}
      </ul>
      <nav className="flex gap-4 text-sm" aria-label="Paginação de conflitos">
        {currentPage > 1 && <Link href={`${pagePath}?pagina=${currentPage - 1}`}>Anteriores</Link>}
        {conflicts.length === 50 && currentPage < MAX_CONFLICT_REVIEW_PAGE
          && <Link href={`${pagePath}?pagina=${currentPage + 1}`}>Próximos</Link>}
      </nav>
    </section>
    {!selectedConflict && <p>Selecione um conflito para examinar as confirmações, evidências e histórico antes de revisar.</p>}
    {selectedConflict && (() => {
        const conflict = selectedConflict
        const canSubmit = conflict.questoes.length > 0
          && conflict.questoes.every((question) => question.confirmacoes.length > 0)
        const savedDecision = (question: typeof conflict.questoes[number]) =>
          question.ultima_revisao ?? question.integridade
        const hasOutdatedDecision = conflict.questoes.some((question) => {
          const previous = savedDecision(question)
          return previous !== null && !sameIds(
            [...previous.aceitas, ...previous.rejeitadas],
            question.confirmacoes.map((confirmation) => confirmation.id),
          )
        })

        return <article key={conflict.conflito_id} className="space-y-4 rounded border p-4">
          <Link className="text-sm underline" href={`${pagePath}?pagina=${currentPage}`}>Voltar à lista</Link>
          <header className="space-y-1">
            <h2 className="text-lg font-semibold">
              {conflict.numero === null ? 'Conflito global' : `Conflito da questão ${conflict.numero}`}
              {' '}· {conflict.tipo} · {conflict.estado === 'open' ? 'aberto' : 'resolvido'}
            </h2>
            <p>{conflict.descricao}</p>
            <p className="text-xs text-muted-foreground">
              Conflito <code>{conflict.conflito_id}</code> · inventário <code>{conflict.inventario_id}</code> ·
              prova <code>{conflict.prova_id}</code> · criado {conflict.criado_em}
            </p>
          </header>

          {hasOutdatedDecision && <p role="alert" className="rounded border border-destructive p-3 text-sm text-destructive">
            A classificação anterior não corresponde às confirmações ativas atuais. Reclassifique todas as opções abaixo;
            a revisão obsoleta continua preservada no histórico.
          </p>}

          {conflict.resolucao_historica && <details className="rounded border p-3">
            <summary className="cursor-pointer font-medium">Registro de resolução do conflito</summary>
            <div className="mt-2 space-y-1 text-sm">
              <p>Registro <code>{conflict.resolucao_historica.id}</code> · {conflict.resolucao_historica.decisao}</p>
              <p>Administrador <code>{conflict.resolucao_historica.resolvido_por}</code> · {conflict.resolucao_historica.resolvido_em}</p>
              <p>Justificativa: {conflict.resolucao_historica.justificativa}</p>
              {conflict.resolucao_historica.evidencia && <p>Evidência: {conflict.resolucao_historica.evidencia}</p>}
            </div>
          </details>}

          <details className="rounded border p-3">
            <summary className="cursor-pointer font-medium">Histórico de revisões ({conflict.revisoes.length})</summary>
            <ol className="mt-3 list-decimal space-y-3 pl-5 text-sm">
              {conflict.revisoes.map((revision) => <li key={revision.id} className="space-y-1">
                <p>Versão {revision.versao} · {revision.criado_em} · administrador <code>{revision.decidido_por}</code></p>
                <p>Revisão <code>{revision.id}</code> · predecessor <code>{revision.anterior_id ?? 'nenhum'}</code></p>
                {revision.resolucao_anterior_id && <p>Resolução legada predecessora <code>{revision.resolucao_anterior_id}</code></p>}
                <p>Justificativa: {revision.justificativa}</p>
                <p>Evidência: {revision.evidencia}</p>
                <ul className="list-disc pl-5">
                  {revision.questoes.map((item) => <li key={item.numero}>
                    Questão {item.numero} · aceitas: {item.aceitas.join(', ') || 'nenhuma'} · rejeitadas: {item.rejeitadas.join(', ') || 'nenhuma'}
                  </li>)}
                </ul>
              </li>)}
            </ol>
          </details>

          {!canSubmit && <p role="alert" className="rounded border border-destructive p-3 text-sm text-destructive">
            Não há confirmações ativas para classificar em pelo menos uma questão deste escopo. A revisão não pode ser enviada
            até que existam candidatas válidas.
          </p>}

          {canSubmit && <form action={reviewDocumentalConflict} className="space-y-4">
            <input type="hidden" name="conflito_id" value={conflict.conflito_id} />
            <input type="hidden" name="token_revisao" value={conflict.token_revisao ?? ''} />
            {conflict.questoes.map((question) => {
              const previous = savedDecision(question)
              const previousAccepted = previous?.aceitas ?? []
              const previousRejected = previous?.rejeitadas ?? []
              const currentIds = question.confirmacoes.map((confirmation) => confirmation.id)
              const outdated = previous !== null && !sameIds(
                [...previousAccepted, ...previousRejected],
                currentIds,
              )
              return <fieldset key={question.numero} className="space-y-3 rounded border p-3">
                <legend className="px-1 font-semibold">Questão {question.numero}</legend>
                {outdated && <p className="text-sm text-destructive">
                  As opções anteriores estão obsoletas; selecione explicitamente uma decisão para cada confirmação atual.
                </p>}
                <ul className="space-y-4">
                  {question.confirmacoes.map((confirmation) => {
                    const checkedAccepted = !outdated && previousAccepted.includes(confirmation.id)
                    const checkedRejected = !outdated && previousRejected.includes(confirmation.id)
                    return <li key={confirmation.id} className="space-y-2 rounded border p-3">
                      <p className="break-all text-sm">
                        Confirmação <code>{confirmation.id}</code> · {confirmation.modalidade} · páginas {confirmation.pagina_inicial}–{confirmation.pagina_final}
                      </p>
                      <p className="text-sm">
                        Formato {confirmation.formato} · regra {confirmation.versao_regra} · SHA-256 <code>{confirmation.documento_sha256}</code>
                        {' '}· atestação multipágina {confirmation.multipagina_atestada ? 'registrada' : 'não registrada'}
                      </p>
                      {confirmation.evidencias.length === 0
                        ? <p className="text-sm text-destructive">Sem fragmentos de evidência persistidos.</p>
                        : <ul className="space-y-2">
                          {confirmation.evidencias.map((evidence, index) => <li key={`${evidence.parte}-${evidence.fragmento}-${index}`}
                            className="rounded bg-muted p-2 text-sm">
                            <strong>{evidence.parte} · fragmento {evidence.fragmento}</strong>
                            <p>Página PDF {evidence.pagina_pdf}
                              {evidence.pagina_impressa ? ` · página impressa ${evidence.pagina_impressa}` : ''}</p>
                            <p className="whitespace-pre-wrap">{evidence.trecho}</p>
                          </li>)}
                        </ul>}
                      <fieldset className="flex flex-wrap gap-4 text-sm">
                        <legend className="sr-only">Classificação da confirmação {confirmation.id}</legend>
                        <label className="flex items-center gap-2">
                          <input type="radio" name={`decision:${question.numero}:${confirmation.id}`} value="aceita"
                            required defaultChecked={checkedAccepted} />
                          Aceita
                        </label>
                        <label className="flex items-center gap-2">
                          <input type="radio" name={`decision:${question.numero}:${confirmation.id}`} value="rejeitada"
                            required defaultChecked={checkedRejected} />
                          Rejeitada
                        </label>
                      </fieldset>
                    </li>
                  })}
                </ul>
                <p className="text-xs text-muted-foreground">
                  Todas as confirmações ativas precisam ser classificadas e pelo menos uma deve ser aceita.
                </p>
              </fieldset>
            })}
            <label className="block space-y-1 text-sm">
              Justificativa obrigatória
              <textarea name="justificativa" required minLength={1} maxLength={2000}
                className="w-full rounded border bg-background p-2" />
            </label>
            <label className="block space-y-1 text-sm">
              Evidência obrigatória da decisão
              <textarea name="evidencia" required minLength={1} maxLength={4000}
                className="w-full rounded border bg-background p-2" />
            </label>
            <Button type="submit">Registrar revisão estruturada</Button>
          </form>}
        </article>
      })()}
  </main>
}
