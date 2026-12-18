import type { NormalizedSelectionCatalog, NormalizedSelectionContest, NormalizedSelectionExam, NormalizedSelectionTaxonomy } from './selection'

export async function readAllPages<T>(fetchPage: (start: number, end: number) => Promise<T[]>): Promise<T[]> {
  const rows: T[] = []
  for (;;) {
    const page = await fetchPage(rows.length, rows.length + 499)
    if (page.length === 0) return rows
    rows.push(...page)
  }
}

export async function loadAuthorizedCatalog(dependencies: {
  listAuthorizedContests(): Promise<NormalizedSelectionContest[]>
  loadContest(contestId: number): Promise<{ exams: NormalizedSelectionExam[]; taxonomy: NormalizedSelectionTaxonomy[] }>
}): Promise<NormalizedSelectionCatalog> {
  const contests = await dependencies.listAuthorizedContests()
  const details = await Promise.all(contests.map((contest) => dependencies.loadContest(contest.id)))
  return {
    contests,
    exams: details.flatMap((detail) => detail.exams),
    taxonomy: details.flatMap((detail) => detail.taxonomy),
  }
}
