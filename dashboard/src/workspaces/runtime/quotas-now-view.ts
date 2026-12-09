/**
 * Quotas · 지금: the Keeper line, the accounts by the server's standing, and
 * the requests running now (RFC
 * quotas-says-who-works-what-is-usable-and-when-limits-free, D1, D2, D8).
 */

import { html } from '../../lib/html'
import { QuotasNowOverview, type QuotasOverviewProps } from './quotas-overview'

export interface QuotasNowViewProps {
  readonly overview: QuotasOverviewProps
  readonly canManageProviders: boolean
  /** Where this session manages provider credentials. */
  readonly credentialsHref: string
  readonly onNavigate: (path: string) => void
}

export function QuotasNowView(props: QuotasNowViewProps) {
  return html`
    <div style=${{ display: 'contents' }} data-testid="quotas-view-now">
      <${QuotasNowOverview}
        ...${props.overview}
        canManageProviders=${props.canManageProviders}
        credentialsHref=${props.credentialsHref}
        onNavigate=${props.onNavigate}
      />
    </div>
  `
}
