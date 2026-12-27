// The comment beside a declaration. After the word because it says why, as a
// line of a foundation does. What our own style sheets say before that is how a
// value is made, where CSS has no words for it.
import { writtenOf } from '../carry/decided.ts'
import { type Definition, splitReason } from '../foundation.ts'
import type { Span } from '../syntax.ts'

/** What stands after a declaration on its line, when that is nothing but a comment. */
export const REST = /^[ \t]*(\/\*(?:[^*\n]|\*(?!\/))*\*\/)?[ \t]*\r?(?=\n|$)/

export interface Beside {
  /** All of it, with the marks that make it a comment. */
  readonly note: string
  /** What stands before the reason. */
  readonly made: string
  readonly because: string | undefined
}
export function beside(text: string, { to }: Span): Beside | undefined {
  const note = REST.exec(text.slice(to))?.[1]
  if (note === undefined) return undefined
  const [made, because] = splitReason(` ${note.slice('/*'.length, -'*/'.length)}`)
  return { note, made, because: because || undefined }
}

/** In CSS a full stop and a hyphen are the same. */
const bare = (text: string) => text.replace(/\s+/g, '').replaceAll('.', '-')
/** The comment, where it says more than the line that its value is in now. */
export function unsaid(one: Beside | undefined, line: Definition | undefined): string | undefined {
  const isIn = one && line && (one.because === undefined || one.because === line.because) && (!one.made || [false, true].some(dark => bare(writtenOf(line, dark)) === bare(one.made)))
  return isIn ? undefined : one?.note
}
