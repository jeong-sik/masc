// The edits of a draft, as the protocol answers them.
import type { Drawn } from '../by-hand/said.ts'
import { edit } from '../nodes.ts'
import type { Answers, SheetEdit } from '../protocol.ts'
import { isBlank } from '../tree.ts'
import type { Values } from '../values.ts'
import { NO_PAGE, refuse } from './refused.ts'

export function edited(sheet: string, parts: readonly { readonly name: string; readonly text: string }[], edits: readonly SheetEdit[], values: Values | undefined, drawn: Drawn | undefined): Answers['edit'] {
  const done = edit(sheet, parts, edits, values, drawn)
  return done.ok ? done.value : refuse('not_applied', `change ${done.edit + 1}: ${done.why}`, ...(isBlank(sheet) ? [NO_PAGE] : []))
}
