// At which end of what holds it something stands.
import type { Across, End, Stack } from './screen.ts'

export const endOf = (at: Across): End => (at === 'center' || at === 'end' ? at : 'start')
export const alongEnd = (along: Stack['along']): End => (along === 'center' || along === 'end' ? along : 'start')
/** Where something stands across, with what its margins take. */
export const pushedBy = (low: boolean | undefined, high: boolean | undefined, usual: End): End => (low && high ? 'center' : low ? 'end' : high ? 'start' : usual)
