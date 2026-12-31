import { setTimeout as delay } from 'node:timers/promises'

/** What the work gives, or what `late` does when it takes longer. The work goes on. */
export const within = <T>(limit: number, work: Promise<T>, late: () => T): Promise<T> => Promise.race([work, delay(limit, undefined, { ref: false }).then(late)])
