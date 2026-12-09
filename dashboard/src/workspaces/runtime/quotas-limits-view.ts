/**
 * Quotas · 한도: what each provider and account has left and when it frees
 * (RFC quotas-says-who-works-what-is-usable-and-when-limits-free, D1). A row
 * opens the account drawer (quotas-account-drawer.ts).
 */

import { html } from '../../lib/html'
import { openAccountDrawer, type AccountDrawerContext } from './quotas-account-drawer'
import { QuotasLimitsOverview, type QuotasOverviewProps } from './quotas-overview'
import type { EnrichedQuotaScope } from './quota-scope-view'

export interface QuotasLimitsViewProps extends AccountDrawerContext {
  readonly overview: QuotasOverviewProps
  readonly enrichedScopes: readonly EnrichedQuotaScope[]
}

export function QuotasLimitsView(props: QuotasLimitsViewProps) {
  return html`
    <div style=${{ display: 'contents' }} data-testid="quotas-view-limits">
      <${QuotasLimitsOverview}
        ...${props.overview}
        onOpenAccount=${(scopeId: string) => {
          const item = props.enrichedScopes.find((scope) => scope.key === scopeId)
          if (item !== undefined) openAccountDrawer(item, props)
        }}
      />
    </div>
  `
}
