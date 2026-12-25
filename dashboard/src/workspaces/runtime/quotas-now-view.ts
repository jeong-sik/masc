/**
 * 「지금 실행」: the turns running now, the Exact lane runs open now, who cannot
 * answer now, and the accounts by the server's standing (RFC
 * quotas-says-who-works-what-is-usable-and-when-limits-free, D1, D2, D8, D13).
 */

import { html } from '../../lib/html'
import { modelsHeld } from './model-names'
import { QuotasNowOverview, type QuotasOverviewProps } from './quotas-overview'
import { useRunningTurns } from './use-running-turns'
import { useRunningLaneRuns } from './use-running-lane-runs'

export interface QuotasNowViewProps {
  readonly overview: QuotasOverviewProps
  /** This session edits the host's provider config: a block on a missing or
   *  refused key links to that account's key (D1). */
  readonly canManageHost: boolean
  readonly onNavigate: (path: string) => void
}

export function QuotasNowView(props: QuotasNowViewProps) {
  const running = useRunningTurns()
  const laneRuns = useRunningLaneRuns()
  const models = modelsHeld.value
  return html`
    <div style=${{ display: 'contents' }} data-testid="quotas-view-now">
      <${QuotasNowOverview}
        ...${props.overview}
        running=${running}
        laneRuns=${laneRuns}
        models=${models}
        canManageHost=${props.canManageHost}
        onNavigate=${props.onNavigate}
      />
    </div>
  `
}
