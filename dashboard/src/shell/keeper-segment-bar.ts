import { SegmentedControl } from '../components/primitives/segmented-control'
import { KEEPER_SEGMENT_COPY, currentUiLang, resolveCopy } from '../lib/copy'
import { html } from '../lib/html'
import {
  keeperNavGroupOf, keeperSegmentOf, keeperSegmentsOf,
  type KeeperEntityTab, type KeeperSegment, type KeeperSettingsSection, type ResolvedRoute,
} from '../routes/router'

interface KeeperSegmentBarProps {
  readonly tab: KeeperEntityTab
  readonly query: ResolvedRoute['query']
  readonly className: string
  readonly onSelect: (tab: KeeperEntityTab, section?: KeeperSettingsSection) => void
}

/** The second row of one Keeper's navigation. The top bar draws it on a phone, the Keeper's header elsewhere. */
export function KeeperSegmentBar({ tab, query, className, onSelect }: KeeperSegmentBarProps) {
  const lang = currentUiLang()
  const group = keeperNavGroupOf(tab)
  const segments = keeperSegmentsOf(group.id, query)
  if (segments.length === 0) return null
  return html`
    <div className=${className} data-testid="keeper-l2-bar" data-keeper-detail-l2=${group.id}>
      <${SegmentedControl}
        ariaLabel=${resolveCopy(group.labelCopy, lang)}
        value=${keeperSegmentOf(tab, query)}
        options=${segments.map((segment) => ({
          value: segment, label: resolveCopy(KEEPER_SEGMENT_COPY[segment], lang), testId: `keeper-l2-${segment}`,
        }))}
        onChange=${(next: KeeperSegment) => {
          switch (next) {
            case 'connections':
            case 'services':
            case 'secrets':
              return onSelect('config', next)
            case 'work-sandbox':
            case 'files':
            case 'prompt':
            case 'config':
              return onSelect(next)
          }
        }}
      />
    </div>
  `
}
