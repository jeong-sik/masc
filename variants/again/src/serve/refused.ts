import type { No, Why } from '../protocol.ts'

/** A question that gets no answer, why, and what whoever asked can do about it. */
export class Refused extends Error implements No {
  readonly why: Why
  readonly say: readonly string[]
  constructor(why: Why, say: readonly string[]) {
    super(say.join('; '))
    this.why = why
    // A text that is quoted can run over several lines. Here each is one.
    this.say = say.map(line => line.replace(/\s+/g, ' '))
  }
}
export function refuse(why: Why, ...say: readonly string[]): never { throw new Refused(why, say) }

/** For whoever takes the elements of a specimen for those of a page. */
export const NO_PAGE = 'there is no page yet, only what the lines of its foundation decide, drawn by itself; change those lines, or send a page'
