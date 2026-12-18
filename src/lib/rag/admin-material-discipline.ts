import {
  listarDisciplinasDaProva,
  listarDisciplinasDoConcurso,
  listarAssuntosDaProva,
  listarAssuntosDoConcurso,
  type NormalizedSelectionCatalog,
} from '@/lib/contest-catalog/selection'

export function listRagMaterialDisciplines(
  catalog: NormalizedSelectionCatalog,
  contestId: number,
  proofId: number | null,
) {
  return proofId === null
    ? listarDisciplinasDoConcurso(catalog, contestId)
    : listarDisciplinasDaProva(catalog, proofId)
}

export function listRagMaterialSubjects(
  catalog: NormalizedSelectionCatalog,
  contestId: number,
  proofId: number | null,
  discipline: string,
) {
  const scopedCatalog = { ...catalog, taxonomy: catalog.taxonomy.filter((item) => item.contestId === contestId) }
  return proofId === null
    ? listarAssuntosDoConcurso(scopedCatalog, contestId, discipline)
    : listarAssuntosDaProva(scopedCatalog, proofId, discipline)
}

export function disciplineAfterProofChange(currentDiscipline: string, availableDisciplines: readonly string[]) {
  return availableDisciplines.includes(currentDiscipline) ? currentDiscipline : ''
}
