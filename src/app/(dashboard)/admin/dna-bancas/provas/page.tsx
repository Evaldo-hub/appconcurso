import { randomUUID } from 'node:crypto'
import Link from 'next/link'
import { z } from 'zod'
import { Button } from '@/components/ui/button'
import { Input } from '@/components/ui/input'
import { documentalInventoryService } from '@/lib/banca-dna/documental-inventory-server'
import { documentalReprocessingService } from '@/lib/banca-dna/documental-reprocessing-server'
import { createAdminClient } from '@/lib/supabase/admin'
import { requireAdmin } from '@/lib/supabase/require-admin'
import {
  activateHistoricalVersion,
  attestMultipageConfirmation,
  importHistoricalExam,
  registerHistoricalDocumentVersion,
  reprocessHistoricalSnapshot,
  requestExtraction,
} from './actions'

export const dynamic = 'force-dynamic'

export default async function HistoricalExamsPage({ searchParams }: {
  searchParams: Promise<Record<string, string | string[] | undefined>>
}) {
  await requireAdmin()
  const params = await searchParams
  const token = z.string().uuid().safeParse(params.tentativa)
  const db = createAdminClient()
  const examsResult = await db.from('banca_provas_historicas')
    .select('id,banca,orgao,concurso_nome,ano,cargo,disciplina,created_at')
    .order('created_at', { ascending: false }).limit(50)
  if (examsResult.error) throw new Error('BANCA_DNA_EXAM_LIST_FAILED')
  const exams = examsResult.data
  const ids = exams.map((exam) => exam.id)
  const [documents, tasks, questions, attestations] = ids.length ? await Promise.all([
    db.from('banca_dna_documentos').select('id,prova_id,tipo,nome_original,sha256,tamanho_bytes,enviado_em,versao,corrente')
      .in('prova_id', ids).order('enviado_em', { ascending: false }).limit(200),
    db.from('banca_dna_tarefas').select('id,prova_id,status,operacao,tentativas,ultimo_erro,criado_em')
      .in('prova_id', ids).order('criado_em', { ascending: false }).limit(500),
    db.from('banca_questoes_historicas').select('id,prova_historica_id,numero_questao,enunciado,alternativas,pagina,revisada')
      .in('prova_historica_id', ids).order('numero_questao').limit(1000),
    documentalInventoryService.listMultipageAttestations(ids),
  ]) : [{ data: [], error: null }, { data: [], error: null }, { data: [], error: null }, []]
  if (documents.error || tasks.error || questions.error) throw new Error('BANCA_DNA_EXAM_DETAILS_FAILED')
  const terminalTaskIds = (tasks.data ?? [])
    .filter((task) => task.operacao === 'extrair_prova' && ['completed', 'failed'].includes(task.status))
    .map((task) => task.id)
  const reprocessingCandidates = terminalTaskIds.length
    ? await documentalReprocessingService.listCandidates(terminalTaskIds)
    : []

  return <div className="space-y-6">
    <div><Link href="/admin/dna-bancas" className="text-sm underline">DNA das Bancas</Link>
      <h1 className="text-2xl font-bold">Provas Históricas</h1>
      <p className="text-sm text-muted-foreground">Documentos privados. Questões extraídas exigem revisão humana.</p>
      <Link href="/admin/dna-bancas/provas/revisoes" className="text-sm underline">Revisar conflitos documentais</Link></div>
    {params.erro && <p role="alert" className="rounded border border-destructive p-3 text-destructive">
      {params.erro === 'reprocessamento'
        ? 'Reprocessamento não concluído. Confira se a tarefa permanece terminal, se não existe outra tarefa ativa e se o inventário continua válido; consulte os logs administrativos.'
        : 'Operação não concluída. Confira os dados, PDFs e a configuração do servidor. Para retomar um envio interrompido, reenvie exatamente os mesmos dados e arquivos neste formulário; consulte os logs administrativos.'}
    </p>}
    {params.sucesso && <p role="status" className="rounded border p-3">
      {params.sucesso === 'reprocessamento'
        ? 'Nova tarefa criada. Um gabarito anterior não revogado é copiado; se estiver revogado, é omitido e a decisão fica registrada na auditoria.'
        : 'Operação concluída.'}
    </p>}
    <form action={importHistoricalExam} className="space-y-3 rounded border p-4">
      <h2 className="text-lg font-semibold">Cadastrar prova e iniciar fila</h2>
      <input type="hidden" name="id" value={token.success ? token.data : randomUUID()} />
      <div className="grid gap-3 md:grid-cols-2">
        {([['banca', 'Banca'], ['instituicao', 'Instituição'], ['concurso', 'Concurso'],
          ['ano', 'Ano'], ['cargo', 'Cargo'], ['disciplina', 'Disciplina']] as const).map(([name, label]) =>
          <label key={name} className="space-y-1 text-sm">{label}
            <Input name={name} required maxLength={name === 'ano' ? 4 : 255}
              type={name === 'ano' ? 'number' : 'text'} min={name === 'ano' ? 1900 : undefined}
              max={name === 'ano' ? 2200 : undefined} /></label>)}
        <label className="space-y-1 text-sm">PDF da prova<Input name="prova" type="file" accept=".pdf,application/pdf" required /></label>
        <label className="space-y-1 text-sm">PDF do gabarito (opcional)<Input name="gabarito" type="file" accept=".pdf,application/pdf" /></label>
      </div>
      <p className="text-sm text-muted-foreground">Até 10 MiB por PDF. O texto da prova será enviado ao Gemini pelo worker.</p>
      <Button type="submit">Cadastrar e solicitar extração</Button>
    </form>
    <section className="space-y-3"><h2 className="text-xl font-semibold">Provas cadastradas</h2>
      <p className="text-sm text-muted-foreground">Até 50 provas recentes; até 500 tarefas e 1.000 questões no total.</p>
      {exams.length === 0 && <p>Nenhuma prova cadastrada.</p>}
      {exams.map((exam) => <article key={exam.id} className="space-y-3 rounded border p-4">
        <h3 className="font-semibold">{exam.banca} · {exam.concurso_nome} · {exam.ano}</h3>
        <p className="text-sm">{exam.orgao} · {exam.cargo} · {exam.disciplina}</p>
        <h4 className="font-medium">Documentos</h4>
        <ul className="space-y-1 text-sm">{documents.data?.filter((item) => item.prova_id === exam.id).map((doc) =>
          <li key={doc.id} className="space-y-1">
            <div><a className="underline" href={`/admin/dna-bancas/provas/documentos/${doc.id}`}>{doc.tipo}: {doc.nome_original}</a>
              {' '}· v{doc.versao} · {doc.corrente ? 'versão corrente' : 'histórica'} · {doc.tamanho_bytes} bytes
              {' '}· SHA-256: {doc.sha256} · {doc.enviado_em}</div>
            {!doc.corrente && <form action={activateHistoricalVersion}>
              <input type="hidden" name="documento_id" value={doc.id} />
              <Button type="submit" variant="outline" size="sm">Ativar versão</Button>
            </form>}
          </li>)}</ul>
        <section className="space-y-3 rounded border p-3">
          <h4 className="font-medium">Atestação de completude multipágina</h4>
          <p className="text-sm text-muted-foreground">
            Revise o escopo e cada trecho de evidência antes de confirmar. A atestação é imutável; se estiver incorreta,
            a confirmação precisa ser revogada e refeita.
          </p>
          {attestations.filter((candidate) => candidate.prova_id === exam.id).length === 0
            ? <p className="text-sm">Nenhuma confirmação multipágina pendente.</p>
            : attestations.filter((candidate) => candidate.prova_id === exam.id).map((candidate) =>
              <article key={candidate.confirmacao_id} className="space-y-3 rounded border p-3">
                <div className="text-sm">
                  <p>Confirmação: <code>{candidate.confirmacao_id}</code></p>
                  <p>Páginas {candidate.pagina_inicial}–{candidate.pagina_final} · modalidade {candidate.modalidade}
                    {' '}· formato {candidate.formato} · regra {candidate.versao_regra}</p>
                  <p>Questões: {candidate.numeros.join(', ')} · SHA-256: <code>{candidate.documento_sha256}</code></p>
                </div>
                <ul className="space-y-2 text-sm">
                  {candidate.evidencias.map((evidence) =>
                    <li key={`${evidence.numero}-${evidence.parte}-${evidence.fragmento}`} className="rounded bg-muted p-2">
                      <strong>Questão {evidence.numero} · {evidence.parte} · fragmento {evidence.fragmento}</strong>
                      <p>Página PDF {evidence.pagina_pdf}
                        {evidence.pagina_impressa ? ` · página impressa ${evidence.pagina_impressa}` : ''}</p>
                      <p className="whitespace-pre-wrap">{evidence.trecho}</p>
                    </li>)}
                </ul>
                <form action={attestMultipageConfirmation} className="space-y-2">
                  <input type="hidden" name="confirmacao_id" value={candidate.confirmacao_id} />
                  <label className="flex items-start gap-2 text-sm">
                    <input name="completude_atestada" type="checkbox" required />
                    Confirmo que revisei as páginas e evidências acima e que o material representa a confirmação completa.
                  </label>
                  <label className="block space-y-1 text-sm">
                    Justificativa da atestação
                    <textarea name="justificativa" required minLength={1} maxLength={2000}
                      className="w-full rounded border bg-background p-2" />
                  </label>
                  <Button type="submit" variant="outline" size="sm">Atestar completude</Button>
                </form>
              </article>)}
        </section>
        <form action={registerHistoricalDocumentVersion} className="space-y-2 rounded border p-3">
          <h5 className="font-medium">Registrar nova versão documental</h5>
          <input type="hidden" name="prova_id" value={exam.id} />
          <label className="mr-3 text-sm">Documento
            <select name="tipo" required className="ml-2 rounded border bg-background p-2">
              <option value="prova">Prova</option><option value="gabarito">Gabarito</option>
            </select>
          </label>
          <label className="block space-y-1 text-sm">PDF da nova versão
            <Input name="documento" type="file" accept=".pdf,application/pdf" required />
          </label>
          <label className="flex items-center gap-2 text-sm">
            <input name="activate" type="checkbox" />
            Ativar após validar e registrar
          </label>
          <Button type="submit" variant="outline" size="sm">Enviar versão</Button>
        </form>
        <h4 className="font-medium">Tarefas</h4>
        <ul className="text-sm">{tasks.data?.filter((task) => task.prova_id === exam.id).map((task) =>
          <li key={task.id} className="space-y-2 py-1">
            <p>{task.operacao} · {task.status} · tentativa {task.tentativas} · {task.criado_em}
              {task.ultimo_erro && ` · erro: ${task.ultimo_erro}`} · <code>{task.id}</code></p>
            {task.operacao === 'extrair_prova' && ['completed', 'failed'].includes(task.status) &&
              <details className="rounded border p-2">
                <summary className="cursor-pointer">Reprocessar snapshot desta tarefa</summary>
                <p className="py-2 text-muted-foreground">
                  A tarefa original e seu histórico serão preservados. Uma nova extração começará sem reutilizar lotes;
                  o banco conferirá novamente a cobertura, a ausência de revogação e de outra tarefa ativa.
                  Um gabarito anterior revogado não será copiado, e sua omissão ficará registrada na auditoria.
                </p>
                {reprocessingCandidates.some((candidate) =>
                  candidate.tarefa_id === task.id && candidate.cobertura_completa)
                  ? <form action={reprocessHistoricalSnapshot} className="space-y-2">
                    <input type="hidden" name="tarefa_anterior_id" value={task.id} />
                    <label className="block">Inventário do snapshot
                      <select name="inventario_id" defaultValue="" required className="ml-2 max-w-full rounded border bg-background p-2">
                        <option value="" disabled>Selecione um inventário com cobertura completa</option>
                        {reprocessingCandidates.filter((candidate) =>
                          candidate.tarefa_id === task.id && candidate.cobertura_completa).map((candidate) =>
                          <option key={candidate.inventario_id} value={candidate.inventario_id}>
                            {candidate.inventario_id} · documento v{candidate.documento_versao} · {candidate.inventario_estado}
                          </option>)}
                      </select>
                    </label>
                    <label className="block">Justificativa
                      <textarea name="justificativa" required maxLength={2000}
                        className="mt-1 w-full rounded border bg-background p-2" />
                    </label>
                    <Button type="submit" variant="outline" size="sm">Criar nova tarefa</Button>
                  </form>
                  : <p>Nenhum inventário com cobertura completa para este snapshot.</p>}
              </details>}
          </li>)}</ul>
        <form action={requestExtraction}><input type="hidden" name="prova_id" value={exam.id} />
          <Button type="submit" variant="outline" size="sm">Solicitar processamento</Button></form>
        <details><summary className="cursor-pointer">Questões extraídas</summary>
          <ul className="space-y-3 text-sm">{questions.data?.filter((q) => q.prova_historica_id === exam.id).map((q) =>
            <li key={q.id}><strong>Questão {q.numero_questao} · página {q.pagina ?? 'não informada'} · {q.revisada ? 'revisada' : 'pendente'}</strong>
              <p className="whitespace-pre-wrap">{q.enunciado}</p>
              <pre className="whitespace-pre-wrap">{JSON.stringify(q.alternativas, null, 2)}</pre></li>)}</ul>
        </details>
      </article>)}
    </section>
  </div>
}
