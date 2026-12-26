// A list within a sentence, as long as somebody reads one there.
import { listed } from './difference/say.ts'

const MOST = 3
/** The first of them, and how many more there are. A single one more is told itself. */
export const few = (all: readonly string[]): string => listed(all.length > MOST + 1 ? [...all.slice(0, MOST), `${all.length - MOST} more`] : all)
