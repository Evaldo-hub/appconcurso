export const BOOTSTRAP_ADMIN_EMAIL = 'evaldotecnico2004@gmail.com'

export function isBootstrapAdminEmail(email: string): boolean {
  return email.trim().toLowerCase() === BOOTSTRAP_ADMIN_EMAIL
}

export function assertInitialConcursoId(value: number): number {
  if (!Number.isSafeInteger(value) || value < 1) {
    throw new Error('Selecione um concurso válido para continuar.')
  }
  return value
}
