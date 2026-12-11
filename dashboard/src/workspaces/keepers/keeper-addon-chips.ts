/**
 * The marks of the Add-ons a Keeper has saved subscriptions to: one small glyph per Add-on, drawn as the
 * Add-on's category.
 *
 * A mark states what is saved and what the Add-on's declaration states; it says nothing of whether the
 * Keeper's turn finds the Add-on's observations (keeper-addon-subscriptions.ts says why). Pointing at a
 * mark names the Add-on, the outputs the subscriptions name, and the ones whose wake is switched on. A
 * mark whose Add-on is switched off is dimmed and says so. With more marks than slots, a count after
 * them names the rest.
 */

import { html } from '../../lib/html'
import { LaneAddonCategoryGlyph } from '../../shell/lane-addon-category-glyph'
import type { KeeperAddonMark } from './keeper-addon-subscriptions'
import './keeper-addon-chips.css'

/** The declaration's switch, said only when it is off. */
const SWITCHED_OFF = 'Add-on 꺼짐'

/**
 * The saved wake flag, in the words the Add-ons tab switches it with. It is the subscription's setting,
 * not a wake that happened or will.
 */
const WAKE_ON = '깨우기 켜짐'

/** What a mark says when pointed at, and what a screen reader reads for it. */
function keeperAddonSays(addon: KeeperAddonMark): string {
  // The run is named only when the subscriptions to this Add-on name more than one.
  const severalRuns = new Set(addon.outputs.map((output) => output.runId)).size > 1
  const outputs = addon.outputs.map((output) => ({
    name: severalRuns ? `${output.runId}/${output.outputId}` : output.outputId,
    wake: output.wake,
  }))
  const waking = outputs.filter((output) => output.wake).map((output) => output.name)
  return [
    addon.title,
    outputs.map((output) => output.name).join(', '),
    ...(waking.length === 0 ? [] : [waking.length === outputs.length ? WAKE_ON : `${WAKE_ON}: ${waking.join(', ')}`]),
    ...(addon.declaration === 'disabled' ? [SWITCHED_OFF] : []),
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
      aria-label=${`저장된 Add-on 구독: ${addons.map(keeperAddonSays).join('; ')}`}
    >
      ${shown.map((addon) => html`
        <span
          key=${addon.installationId}
          className="kp-addon-chip"
          data-addon=${addon.installationId}
          data-declaration=${addon.declaration}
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
