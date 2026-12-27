// The edits of a draft, as the protocol answers them.
import { edit } from '../nodes.ts'
import { pagesIn, Unclear } from '../pages.ts'
import type { Answers, SheetEdit } from '../protocol.ts'
import { isBlank } from '../tree.ts'
import { NO_PAGE, refuse } from './refused.ts'

type Parts = readonly { readonly name: string; readonly text: string }[]

/** Why nobody can tell the pages of a sheet apart, or nothing. */
function unclear(sheet: string, parts: Parts): string | undefined {
  try { pagesIn(sheet, parts.map(({ name }) => name)) } catch (problem) {
    if (problem instanceof Unclear) return problem.message
    throw problem
  }
  return undefined
}

export function edited(sheet: string, parts: Parts, edits: readonly SheetEdit[]): Answers['edit'] {
  const done = edit(sheet, parts, edits)
  if (!done.ok) return refuse('not_applied', `change ${done.edit + 1}: ${done.why}`, ...(isBlank(sheet) ? [NO_PAGE] : []))
  const now = unclear(done.value.sheet, done.value.parts)
  // Such a draft could not be drawn. One whose pages were unclear before may be mended in several steps.
  return now !== undefined && unclear(sheet, parts) === undefined ? refuse('not_applied', now) : done.value
}
