// The parts that what came of an edit is told in. The add-on sorts it with its
// proven code: `told` in DesignLinesLaws.v. This says the same for the command
// line and for tests, where there is no add-on.
import type { Changed } from '../protocol.ts'

export interface Telling { readonly asked: readonly Changed[]; readonly followed: readonly Changed[]; readonly unasked: readonly Changed[] }

/** `edited` are the names whose lines were written anew, and what `edit` answers by that name. */
export function told(edited: readonly string[], changed: readonly Changed[]): Telling {
  const own = new Set(edited), others = changed.filter(c => !own.has(c.key))
  const reached = new Set(edited), follows = (c: Changed) => c.because.some(key => reached.has(key))
  for (let before = 0; before < reached.size;) {
    before = reached.size
    for (const c of others) if (follows(c)) reached.add(c.key)
  }
  return { asked: changed.filter(c => own.has(c.key)), followed: others.filter(follows), unasked: others.filter(c => !follows(c)) }
}
