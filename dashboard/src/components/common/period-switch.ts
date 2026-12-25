/** The period of what stands right under it. One period is kept for every screen that has the switch. */
import { html } from '../../lib/html'
import { offeredWindow, setTimeWindow, timeWindow, type TimeWindow } from '../../core/time-window'
import { SegmentedControl } from '../primitives/segmented-control'

export const PERIOD_WORDS: Readonly<Record<TimeWindow, string>> = { '24h': '24시간', '7d': '7일', '30d': '30일' }

export function PeriodSwitch({ choices, of }: {
  /** Only the periods the reads under it can answer. */
  readonly choices: readonly TimeWindow[]
  /** What the period belongs to, for a screen reader. */
  readonly of: string
}) {
  return html`
    <${SegmentedControl}
      value=${offeredWindow(timeWindow.value, choices)}
      options=${choices.map((win) => ({ value: win, label: PERIOD_WORDS[win] }))}
      onChange=${setTimeWindow}
      ariaLabel=${`${of} 기간`}
      testId="period-switch"
    />
  `
}
