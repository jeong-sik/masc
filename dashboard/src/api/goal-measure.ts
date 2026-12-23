// What a Goal measures (lib/goal_measure/goal_measure.ml). Three shapes: a
// count out of a total, a quantity against a limit, or a condition that holds
// or does not.

export type GoalMeasureDirection = 'at_least' | 'at_most'

export type GoalMeasure =
  | { readonly kind: 'count'; readonly noun: string; readonly total: number }
  | { readonly kind: 'quantity'; readonly unit: string; readonly direction: GoalMeasureDirection; readonly target: number }
  | { readonly kind: 'done_when'; readonly condition: string }

/** One line for a screen: `14 층`, `≤ 100 ms`, or the condition itself.
 *  String(number) is the shortest text that reads back as the same number,
 *  so a target such as 1048576 is shown whole. */
export function goalMeasureText(measure: GoalMeasure): string {
  switch (measure.kind) {
    case 'count':
      return `${measure.total} ${measure.noun}`
    case 'quantity':
      return `${measure.direction === 'at_least' ? '≥' : '≤'} ${String(measure.target)} ${measure.unit}`
    case 'done_when':
      return measure.condition
  }
}
