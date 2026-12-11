/**
 * The marks of the Add-ons a Keeper subscribes to: one small glyph per Add-on and run, drawn as the
 * Add-on's category.
 *
 * A subscription the Keeper finds nothing new through is dimmed: the subscription stays, so the mark
 * stays. One whose state the Add-on list does not tell is drawn as it is, and says so. Pointing at a
 * mark names the Add-on, the outputs the Keeper reads there, whether a new observation wakes the
 * Keeper, and why nothing new arrives when that is so. With more marks than slots, a count after them
 * names the rest.
 */

import { html } from '../../lib/html'
import { LaneAddonCategoryGlyph } from '../../shell/lane-addon-category-glyph'
import type { KeeperAddonMark, KeeperAddonMarkState } from './keeper-addon-subscriptions'
import './keeper-addon-chips.css'

/** What the mark adds about its subscription; nothing while the Keeper finds new observations through it. */
const STATE_NOTES: Readonly<Record<KeeperAddonMarkState, string | null>> = {
  on: null,
  failed: 'worker 실패',
  ambiguous: '같은 이름으로 도는 worker 가 여럿이라 받지 못함',
  keeper_cannot_read: '이 Keeper 는 읽을 수 없음',
  other_run: '다른 묶음이라 받지 못함',
  off: '꺼짐',
  detached: '미부착',
  unknown: '상태 모름',
}

const WAKES_NOTE = '새 관측 시 깨움'

/** What a mark says when pointed at, and what a screen reader reads for it. */
function keeperAddonSays(addon: KeeperAddonMark): string {
  const note = STATE_NOTES[addon.state]
  return [
    addon.title,
    addon.outputs.join(', '),
    ...(addon.wakes ? [WAKES_NOTE] : []),
    ...(note === null ? [] : [note]),
  ].join(' · ')
}

interface KeeperAddonChipsProps {
  readonly addons: readonly KeeperAddonMark[]
  /** How many marks are drawn. The ones past them are counted after the marks. */
  readonly slots: number
  /** `md` draws the marks at the size of the header's pills. */
  readonly size?: 'sm' | 'md'
}

export function KeeperAddonChips({ addons, slots, size = 'sm' }: KeeperAddonChipsProps) {
  if (addons.length === 0) return null
  const shown = addons.slice(0, slots)
  const folded = addons.slice(shown.length)
  return html`
    <span
      className="kp-addons"
      role="img"
      data-size=${size}
      data-testid="keeper-addon-chips"
      aria-label=${`구독하는 Add-on: ${addons.map(keeperAddonSays).join('; ')}`}
    >
      ${shown.map((addon) => html`
        <span
          key=${`${addon.installationId}\n${addon.runId}`}
          className="kp-addon-chip"
          data-addon=${addon.installationId}
          data-run=${addon.runId}
          data-state=${addon.state}
          title=${keeperAddonSays(addon)}
        >
          <${LaneAddonCategoryGlyph} category=${addon.category} />
        </span>
      `)}
      ${folded.length > 0 && html`
        <span className="kp-addons-more" title=${folded.map(keeperAddonSays).join('\n')}>+${folded.length}</span>
      `}
    </span>
  `
}
