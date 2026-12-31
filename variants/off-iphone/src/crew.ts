// Works that are shared out between hands, each with a tool of its own.
import { availableParallelism } from 'node:os'

/**
 * So many pages of one drawing are open at once. Each has a program of its own, and one program paints for all of them, so a
 * third page mostly waits, and each holds as much memory as the first.
 */
export const PAGES = availableParallelism() > 2 ? 2 : 1

export interface Crew<T> {
  /**
   * Gives this to the next hand, and after the last one to the first again. A hand does what it was given one after the other, so
   * the same works come to the same hands in the same order every time. Once one has failed, those that wait do not begin any more.
   */
  put<R>(work: (tool: T) => Promise<R>): Promise<R>
  /** Waits until nothing goes on any more, also where one has failed, and puts the tools away. It throws what went wrong first, or tells the tools in the order of the hands. */
  done(): Promise<readonly T[]>
}

interface Hand<T> {
  took: Promise<{ readonly tool: T }> | undefined
  /** What it was given last, which never fails here. */
  last: Promise<unknown>
}

/** A hand takes up its tool with its first work. */
export function crew<T>(hands: number, takeUp: () => Promise<T>, putAway: (tool: T) => Promise<unknown>): Crew<T> {
  const all = Array.from({ length: hands }, (): Hand<T> => ({ took: undefined, last: Promise.resolve() }))
  let given = 0, failed: { readonly why: unknown } | undefined
  const fail = (why: unknown) => { failed ??= { why } }
  const begin = async <R>(hand: Hand<T>, before: Promise<unknown>, work: (tool: T) => Promise<R>): Promise<R> => {
    await before
    if (failed) throw failed.why
    try {
      const { tool } = await (hand.took ??= takeUp().then(tool => ({ tool })))
      return await work(tool)
    } catch (why) { fail(why); throw why }
  }
  return {
    put(work) {
      const hand = all[given++ % hands]!, did = begin(hand, hand.last, work)
      hand.last = did.catch(() => undefined)
      return did
    },
    async done() {
      // One that goes on can give out others.
      for (let known = -1; known !== given;) {
        known = given
        await Promise.all(all.map(hand => hand.last))
      }
      const tools = (await Promise.allSettled(all.flatMap(hand => hand.took ?? []))).flatMap(took => (took.status === 'fulfilled' ? [took.value.tool] : []))
      await Promise.all(tools.map(tool => putAway(tool).catch(fail)))
      if (failed) throw failed.why
      return tools
    },
  }
}
