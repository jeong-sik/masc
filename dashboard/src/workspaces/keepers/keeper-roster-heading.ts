/** A group's heading in the list. Pressing it closes the group or opens it. */

import { ChevronDown, Settings } from 'lucide-react'
import { html } from '../../lib/html'
import { keeperGroupLabel } from '../../lib/keeper-group'
import { toggleRosterGroup, type RosterGroup } from './keeper-roster-groups'

export function KeeperGroupHeading({ group, onSettings, ...line }: {
  readonly group: RosterGroup
  /** Opens the settings of the group with this id. Without it the heading has no button for them. */
  readonly onSettings?: (id: string) => void
  /** The class and the attributes a line has for the group it stands in. */
  readonly className?: string
}) {
  const name = keeperGroupLabel(group.group)
  const id = typeof group.group === 'string' ? group.group : null
  return html`
    <button
      ...${line}
      type="button"
      className=${`kp-roster-group ${line.className ?? ''}`.trim()}
      aria-expanded=${group.open ? 'true' : 'false'}
      onClick=${() => toggleRosterGroup(group.key)}
    >
      <${ChevronDown} className="kp-roster-group-mark" size=${14} aria-hidden="true" />
      <span className="kp-roster-group-name" title=${name}>${name}</span>
      <span className="kp-roster-group-size tnum">${group.size}</span>
      ${group.working > 0 && html`
        <span className="kp-roster-group-count tnum" data-tone="brass" title=${`턴 실행 중 ${group.working}`}>
          <span className="sr-only">턴 실행 중 </span>${group.working}
        </span>
      `}
      ${group.stuck > 0 && html`
        <span className="kp-roster-group-count tnum" data-tone="bad" title=${`확인 필요 ${group.stuck}`}>
          <span className="sr-only">확인 필요 </span>${group.stuck}
        </span>
      `}
    </button>
    ${id !== null && onSettings && html`
      <button type="button" className="kp-roster-more" data-group-key=${group.key} aria-label=${`${name} 그룹 설정`} title="그룹 설정" onClick=${() => onSettings(id)}>
        <${Settings} size=${14} aria-hidden="true" />
      </button>
    `}
  `
}
