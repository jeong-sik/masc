// The edits of a draft, as the protocol answers them.
import { edit } from '../nodes.ts'
import type { Answers, SheetEdit } from '../protocol.ts'
import { NO_PAGE, refuse } from './refused.ts'

export function edited(sheet: string, parts: readonly { readonly name: string; readonly text: string }[], edits: readonly SheetEdit[]): Answers['edit'] {
  const done = edit(sheet, parts, edits)
  return done.ok ? done.value : refuse('not_applied', `change ${done.edit + 1}: ${done.why}`, ...(sheet.trim() ? [] : [NO_PAGE]))
}
