// Android has a limit for how long a function is, and people have one before
// that. Where many things stand beside each other, several functions have them.
import type { Code } from '../code.ts'

/** So many lines of one part are easier to read under a name of their own. */
export const LONG = 40
const MANY = 240

/** Some of the things, for a function of its own, or what stays where it is. */
export interface Piece { readonly code: Code; readonly stays: boolean }

/** `stays` says of one that a function of its own would be without something that it needs. */
export function piecesOf(kids: readonly Code[], stays: (i: number) => boolean): readonly Piece[] {
  if (kids.flat().length <= MANY) return kids.map(code => ({ code, stays: true }))
  const all: Piece[] = []
  kids.forEach((code, i) => {
    const last = all.at(-1)
    if (stays(i)) all.push({ code, stays: true })
    else if (last && !last.stays && last.code.length + code.length <= MANY / 2) all.splice(-1, 1, { code: [...last.code, ...code], stays: false })
    else all.push({ code, stays: false })
  })
  // A few lines beside something that stays are no piece of their own.
  return all.some(one => one.stays) ? all.map(one => (one.code.length <= LONG ? { ...one, stays: true } : one)) : all
}
