import type { ChangeEvent, FocusEvent } from 'react'
import { useManualTabs } from '../../components/primitives/use-manual-tabs'
import { NAV_ACCESS_COPY, currentUiLang, resolveCopy } from '../../lib/copy'
import { html } from '../../lib/html'
import {
  KEEPER_NAV_GROUPS,
  currentRoute,
  keeperNavGroupOf,
  keeperTabAddress,
  navigate,
  type KeeperEntityTab,
  type KeeperSettingsSection,
  type ResolvedRoute,
} from '../../routes/router'
import { KeeperSegmentBar } from '../../shell/keeper-segment-bar'
import { preloadRegisteredSubroute } from '../subroute-preloaders'
import '../../shell/shell-ux.css'

interface DetailTabsProps {
  readonly activeTab: KeeperEntityTab
  readonly query: ResolvedRoute['query']
  readonly onSelectTab: (tab: KeeperEntityTab) => void
  readonly panelId?: string
}

// On the list route the shell has no Keeper navigation. On a named route it has the
// first row, and keepers-header.css leaves only the second row here. The detail pane
// can be much narrower than the viewport after resizing the roster.
export function KeeperDetailTabs({ activeTab, query, onSelectTab, panelId }: DetailTabsProps) {
  const lang = currentUiLang()
  const activeGroup = keeperNavGroupOf(activeTab)
  const tabs = useManualTabs(activeGroup.id, panelId)

  const keepFocusOnResize = (event: FocusEvent<HTMLDivElement>) => {
    if (event.relatedTarget || event.target.getClientRects().length) return
    const selector = event.target instanceof HTMLSelectElement ? '[aria-selected="true"]' : 'select'
    const replacement = event.currentTarget.querySelector<HTMLElement>(selector)
    if (replacement?.getClientRects().length) replacement.focus({ preventScroll: true })
  }

  return html`
    <div className="kp-detail-nav" onBlur=${keepFocusOnResize}>
      <div className="kp-tabs" ...${tabs.list} aria-label=${resolveCopy(NAV_ACCESS_COPY.keeperDetailTabs, lang)}>
        ${KEEPER_NAV_GROUPS.map((group) => {
          const tabProps = tabs.tab(group.id)
          const warm = () => preloadRegisteredSubroute('keepers', group.defaultTab)
          return html`
            <button key=${group.id} type="button" className="kp-tab" ...${tabProps}
              onPointerEnter=${warm}
              onPointerDown=${warm}
              onFocus=${(event: FocusEvent<HTMLButtonElement>) => {
                tabProps.onFocus(event)
                warm()
              }}
              onClick=${() => onSelectTab(group.defaultTab)}>
              ${resolveCopy(group.labelCopy, lang)}
            </button>
          `
        })}
      </div>
      <select className="kp-input" aria-label=${resolveCopy(NAV_ACCESS_COPY.keeperDetailView, lang)} aria-controls=${panelId}
        value=${activeGroup.id}
        onChange=${(event: ChangeEvent<HTMLSelectElement>) => {
          const selected = KEEPER_NAV_GROUPS.find((group) => group.id === event.currentTarget.value)
          if (selected) onSelectTab(selected.defaultTab)
        }}>
        ${KEEPER_NAV_GROUPS.map((group) => html`
          <option key=${group.id} value=${group.id}>${resolveCopy(group.labelCopy, lang)}</option>
        `)}
      </select>
      <${KeeperSegmentBar} className="kp-l2-bar" tab=${activeTab} query=${query}
        onSelect=${(tab: KeeperEntityTab, next?: KeeperSettingsSection) => {
          const live = currentRoute.peek()
          if (live.workspace === 'keepers' && live.entityId) navigate(keeperTabAddress(live.entityId, live.query, tab, next))
          else onSelectTab(tab)
        }} />
    </div>
  `
}
