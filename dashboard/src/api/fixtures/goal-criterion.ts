// Goal measures in the shape the server writes them
// (Goal_measure.to_yojson, lib/goal/goal_document.ml).
// Tests reuse these fixtures so a change of the server shape is fixed in one place.

import type { GoalMeasure } from '../goal-measure'

export const countMeasure: GoalMeasure = { kind: 'count', noun: 'services', total: 3 }
export const quantityMeasure: GoalMeasure = { kind: 'quantity', unit: 'ms', direction: 'at_most', target: 100 }
export const doneWhenMeasure: GoalMeasure = { kind: 'done_when', condition: 'the fixture ships' }
