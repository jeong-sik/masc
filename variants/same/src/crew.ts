// Works that go on beside each other, so many at once.
import { availableParallelism } from 'node:os'

/**
 * So many pages of one drawing are open at once. Each has a program of its own, and one program paints for all of them, so a
 * third page mostly waits, and each holds as much memory as the first. How many there are changes nothing of what comes out.
 */
export const PAGES = availableParallelism() > 2 ? 2 : 1

export interface Crew {
  /** Does this as soon as there is room for it. Once one has failed, those that wait do not begin any more. */
  put<T>(work: () => Promise<T>): Promise<T>
  /** Waits until nothing goes on any more, also where one has failed, and throws what went wrong first. */
  done(): Promise<void>
}

export function crew(most: number): Crew {
  const waiting: (() => void)[] = [], under = new Set<Promise<void>>()
  let busy = 0, failed: { readonly why: unknown } | undefined
  const begin = async <T>(work: () => Promise<T>): Promise<T> => {
    if (busy < most) busy++
    else await new Promise<void>(go => { waiting.push(go) })
    try {
      if (failed) throw failed.why
      return await work()
    }
    catch (why) { failed ??= { why }; throw why }
    finally {
      // Whoever waits first takes the place.
      const next = waiting.shift()
      if (next) next(); else busy--
    }
  }
  return {
    put(work) {
      const came = begin(work), over: Promise<void> = came.then(() => undefined, () => undefined).finally(() => { under.delete(over) })
      under.add(over)
      return came
    },
    async done() {
      while (under.size) await Promise.all(under)
      if (failed) throw failed.why
    },
  }
}
