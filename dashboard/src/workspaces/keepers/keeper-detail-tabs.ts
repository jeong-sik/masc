import type { ChangeEvent, FocusEvent } from 'react'
import { useManualTabs } from '../../components/primitives/use-manual-tabs'
import { html } from '../../lib/html'
import { KEEPER_ENTITY_TABS, KEEPER_ENTITY_TAB_LABELS, type KeeperEntityTab } from '../../routes/router'

interface DetailTabsProps {
  readonly activeTab: KeeperEntityTab
  readonly onSelectTab: (tab: KeeperEntityTab) => void
  readonly panelId?: string
}

// On the list route the shell has no Keeper navigation. The detail pane
// can be much narrower than the viewport after resizing the roster.
export function KeeperDetailTabs({ activeTab, onSelectTab, panelId }: DetailTabsProps) {
  const tabs = useManualTabs(activeTab, panelId)
  const keepFocusOnResize = (event: FocusEvent<HTMLDivElement>) => {
    if (event.relatedTarget || event.target.getClientRects().length) return
    const selector = event.target instanceof HTMLSelectElement ? '[aria-selected="true"]' : 'select'
    const replacement = event.currentTarget.querySelector<HTMLElement>(selector)
    if (replacement?.getClientRects().length) replacement.focus({ preventScroll: true })
  }
  return html`
    <div className="kp-detail-nav" onBlur=${keepFocusOnResize}>
      <div className="kp-tabs" ...${tabs.list} aria-label="Keeper 상세 탭">
        ${KEEPER_ENTITY_TABS.map((tab) => html`
          <button key=${tab} type="button" className="kp-tab" ...${tabs.tab(tab)}
            onClick=${() => onSelectTab(tab)}>
            ${KEEPER_ENTITY_TAB_LABELS[tab]}
          </button>
        `)}
      </div>
      <select className="kp-input" aria-label="Keeper 상세 보기" aria-controls=${panelId}
        value=${activeTab}
        onChange=${(event: ChangeEvent<HTMLSelectElement>) => {
          const selected = KEEPER_ENTITY_TABS.find((tab) => tab === event.currentTarget.value)
          if (selected) onSelectTab(selected)
        }}>
        ${KEEPER_ENTITY_TABS.map((tab) => html`
          <option key=${tab} value=${tab}>${KEEPER_ENTITY_TAB_LABELS[tab]}</option>
        `)}
      </select>
    </div>
  `
}
