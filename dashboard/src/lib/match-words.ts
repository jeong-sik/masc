/** The words of a search, in lower case. A comma parts words as a space does. */
export function wordsOf(query: string): readonly string[] {
  return query.toLowerCase().split(/[\s,]+/).filter(Boolean)
}

/** How many of the words are somewhere in the terms, in any order and case. */
export function wordsFound(words: readonly string[], terms: readonly (string | null | undefined)[]): number {
  const text = terms.filter(Boolean).join('\n').toLowerCase()
  return words.filter((word) => text.includes(word)).length
}

/** Whether every word of the query is in the terms. An empty query matches. */
export function matchesEveryWord(query: string, terms: readonly (string | null | undefined)[]): boolean {
  const words = wordsOf(query)
  return wordsFound(words, terms) === words.length
}
