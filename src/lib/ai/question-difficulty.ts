export type QuestionDifficulty = 'facil' | 'media' | 'dificil'
export type DisplayQuestionDifficulty = 'Fácil' | 'Média' | 'Difícil'

const databaseDifficulty: Record<DisplayQuestionDifficulty, QuestionDifficulty> = {
  Fácil: 'facil',
  Média: 'media',
  Difícil: 'dificil',
}

export function toDatabaseQuestionDifficulty(value: DisplayQuestionDifficulty): QuestionDifficulty {
  return databaseDifficulty[value]
}
