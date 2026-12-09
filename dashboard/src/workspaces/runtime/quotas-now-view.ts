/**
 * Quotas · 지금: the turns running now, the Keeper and Exact lane lines, and
 * the accounts by the server's standing (RFC
 * quotas-says-who-works-what-is-usable-and-when-limits-free, D1, D2, D8).
 */

import { html } from '../../lib/html'
import { QuotasNowOverview, type QuotasOverviewProps } from './quotas-overview'
import { useRunningTurns } from './use-running-turns'

export interface QuotasNowViewProps {
  readonly overview: QuotasOverviewProps
  /** This session edits the host's provider config: a block on a missing or
   *  refused key links to that account's key (D1). */
  readonly canManageHost: boolean
  readonly onNavigate: (path: string) => void
}

export function QuotasNowView(props: QuotasNowViewProps) {
  const running = useRunningTurns()
  return html`
    <div style=${{ display: 'contents' }} data-testid="quotas-view-now">
      <${QuotasNowOverview}
        ...${props.overview}
        running=${running}
        canManageHost=${props.canManageHost}
        onNavigate=${props.onNavigate}
      />
    </div>
  `
}
