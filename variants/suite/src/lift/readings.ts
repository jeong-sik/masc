// A page as it was laid out on each screen.
import type { Comes } from './ask.ts'
import type { Dressed, Wearer } from './won.ts'

export interface Reading extends Omit<Dressed, 'wearers'> {
  readonly width: number
  readonly wearers: ReadonlyMap<string, Wearer>
  readonly comes: Comes
  /** The selectors of its custom properties that find the page itself, and nothing in it. */
  readonly whole: ReadonlySet<string>
}
export interface Readings {
  readonly narrow: Reading
  /** On the screens between the two, from the narrowest on. */
  readonly between: readonly Reading[]
  readonly wide: Reading
  /** On the wide screen in the dark, where the page can be another one there. */
  readonly night: Reading | undefined
}

/** In the light, from the narrow screen to the wide one. */
export const byDay = ({ narrow, between, wide }: Readings): readonly Reading[] => [narrow, ...between, wide]
/** All of them, the dark one last. */
export const everyOne = (readings: Readings): readonly Reading[] => [...byDay(readings), ...(readings.night ? [readings.night] : [])]
/** Those that a picture was taken of, in the order of the pictures. */
export const pictured = ({ narrow, wide, night }: Readings): readonly Reading[] => [narrow, wide, ...(night ? [night] : [])]
