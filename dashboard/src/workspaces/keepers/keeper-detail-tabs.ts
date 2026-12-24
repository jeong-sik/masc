import { useEffect, useState, type ChangeEvent, type FocusEvent } from 'react'
import { SegmentedControl } from '../../components/primitives/segmented-control'
import { useManualTabs } from '../../components/primitives/use-manual-tabs'
import { KEEPER_SEGMENT_COPY, NAV_ACCESS_COPY, currentUiLang, resolveCopy } from '../../lib/copy'
import { html } from '../../lib/html'
import { keeperPath } from '../../routes/paths'
import {
  KEEPER_NAV_GROUPS,
  currentRoute,
  keeperNavGroupOf,
  navigate,
  routeAddress,
  type KeeperEntityTab,
} from '../../routes/router'
import '../../shell/shell-ux.css'

interface DetailTabsProps {
  readonly activeTab: KeeperEntityTab
  readonly onSelectTab: (tab: KeeperEntityTab) => void
  readonly panelId?: string
  readonly section?: string
}

type SettingsSegment = 'config' | 'prompt' | 'connections'

function isConnectionsSection(section: string | undefined): boolean {
  return section === 'connections' || section === 'oauth' || section === 'slack-bot'
}

// On the list route the shell has no Keeper navigation. On a named route it has the
// first row, and keepers.css leaves only the second row here. The detail pane
// can be much narrower than the viewport after resizing the roster.
export function KeeperDetailTabs({ activeTab, onSelectTab, panelId, section }: DetailTabsProps) {
  const lang = currentUiLang()
  const [routeSection, setRouteSection] = useState<string | undefined>(() => currentRoute.peek().query.section)
  useEffect(() => {
    if (section !== undefined) return
    const sync = (next: ReturnType<typeof currentRoute.peek>) => {
      if (next.workspace === 'keepers' && next.entityId && next.entityTab === activeTab) {
        setRouteSection(next.query.section)
      }
    }
    sync(currentRoute.peek())
    return currentRoute.subscribe(sync)
  }, [activeTab, section])
  const activeSection = section ?? routeSection
  const activeGroup = keeperNavGroupOf(activeTab)
  const tabs = useManualTabs(activeGroup.id, panelId)

  const keepFocusOnResize = (event: FocusEvent<HTMLDivElement>) => {
    if (event.relatedTarget || event.target.getClientRects().length) return
    const selector = event.target instanceof HTMLSelectElement ? '[aria-selected="true"]' : 'select'
    const replacement = event.currentTarget.querySelector<HTMLElement>(selector)
    if (replacement?.getClientRects().length) replacement.focus({ preventScroll: true })
  }

  const navigateKeeperSegment = (targetTab: KeeperEntityTab, section?: 'connections') => {
    const live = currentRoute.peek()
    if (live.workspace === 'keepers' && live.entityId) {
      const query: Record<string, string> = {}
      if (live.query.scope === 'personal') query.scope = 'personal'
      if (section) query.section = section
      navigate(routeAddress({ path: keeperPath(live.entityId, targetTab), query }))
      return
    }
    onSelectTab(targetTab)
  }

  const settingsSegment: SettingsSegment = activeTab === 'prompt'
    ? 'prompt'
    : activeTab === 'config' && isConnectionsSection(activeSection)
      ? 'connections'
      : 'config'

  return html`
    <div className="kp-detail-nav" onBlur=${keepFocusOnResize}>
      <div className="kp-tabs" ...${tabs.list} aria-label=${resolveCopy(NAV_ACCESS_COPY.keeperDetailTabs, lang)}>
        ${KEEPER_NAV_GROUPS.map((group) => html`
          <button key=${group.id} type="button" className="kp-tab" ...${tabs.tab(group.id)}
            onClick=${() => onSelectTab(group.defaultTab)}>
            ${resolveCopy(group.labelCopy, lang)}
          </button>
        `)}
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
      ${activeGroup.id === 'workspace' && html`
        <div className="kp-l2-bar" data-testid="keeper-l2-bar" data-keeper-detail-l2="workspace">
          <${SegmentedControl}
            ariaLabel=${resolveCopy(activeGroup.labelCopy, lang)}
            value=${activeTab === 'files' ? 'files' : 'work-sandbox'}
            options=${[
              { value: 'work-sandbox', label: resolveCopy(KEEPER_SEGMENT_COPY['work-sandbox'], lang), testId: 'keeper-l2-work-sandbox' },
              { value: 'files', label: resolveCopy(KEEPER_SEGMENT_COPY.files, lang), testId: 'keeper-l2-files' },
            ]}
            onChange=${(next: 'work-sandbox' | 'files') => navigateKeeperSegment(next)}
          />
        </div>
      `}
      ${activeGroup.id === 'settings' && html`
        <div className="kp-l2-bar" data-testid="keeper-l2-bar" data-keeper-detail-l2="config">
          <${SegmentedControl}
            ariaLabel=${resolveCopy(activeGroup.labelCopy, lang)}
            value=${settingsSegment}
            options=${[
              { value: 'config', label: resolveCopy(KEEPER_SEGMENT_COPY.config, lang), testId: 'keeper-l2-config' },
              { value: 'prompt', label: resolveCopy(KEEPER_SEGMENT_COPY.prompt, lang), testId: 'keeper-l2-prompt' },
              { value: 'connections', label: resolveCopy(KEEPER_SEGMENT_COPY.connections, lang), testId: 'keeper-l2-connections' },
            ]}
            onChange=${(next: SettingsSegment) => {
              if (next === 'connections') navigateKeeperSegment('config', 'connections')
              else navigateKeeperSegment(next)
            }}
          />
        </div>
      `}
    </div>
  `
}
