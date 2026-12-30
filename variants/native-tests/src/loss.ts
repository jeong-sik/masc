// What a design loses on its way into another format or out of one. Every
// import and every export hands over a list of these, so that nothing is left
// out in silence.

export type Outcome =
  /** It says the same in other words, such as a relation that became a number at one width. */
  | 'approximated'
  /** The format has no place for it. */
  | 'dropped'
  /** It is carried as something that can no longer be changed by name, such as text as a picture. */
  | 'frozen'

export interface Loss {
  /** The file or format, such as tokens.json. */
  readonly in: string
  /** The name, element or line that it is about. */
  readonly what: string
  readonly outcome: Outcome
  /** What the reader of the other side gets instead, in one sentence. */
  readonly say: string
}

const FEW = 3
/** The first of many names, and how many more there are. */
export const few = (names: readonly string[]): string => `${names.slice(0, FEW).join(', ')}${names.length > FEW ? ` and ${names.length - FEW} more` : ''}`
