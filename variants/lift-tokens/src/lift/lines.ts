// Where a value stands in a foundation, by what it is for.
import type { Facet } from '../foundation.ts'
import type { Sort } from './decides.ts'

export const FACET: Readonly<Record<Sort, Facet>> = {
  colour: 'colour', face: 'type', weight: 'type', lead: 'type', track: 'type', size: 'scale', ratio: 'scale', space: 'space', measure: 'space', radius: 'shape', line: 'shape', shadow: 'shape', angle: 'shape', time: 'motion', curve: 'motion',
}
