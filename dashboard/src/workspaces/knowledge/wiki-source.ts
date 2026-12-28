import type { WikiSource } from '../../__generated__/WikiPageDetail_page.graphql'

export type { WikiSource }

/** Where a page's text comes from, in the order that the pickers list them. */
export const WIKI_SOURCES = [
  'DIRECT_EXPERIENCE',
  'RESEARCH',
  'EXPERIMENT',
  'OBSERVATION',
] as const satisfies readonly WikiSource[]

export function wikiSourceLabel(source: WikiSource): string {
  return source.toLowerCase()
}

/** The source that a picker's option names. `null` for the option that names none. */
export function wikiSourceOf(option: string): WikiSource | null {
  return WIKI_SOURCES.find((source) => source === option) ?? null
}
