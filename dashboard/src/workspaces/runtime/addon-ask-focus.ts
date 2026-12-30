import { addonAskKey } from './addon-asks-read'
import { hostWaits } from './addon-host-wait'
import { configurationOf } from './addon-rack'
import { isServingWorker, type LaneAddonAskRow, type LaneAddonInstanceRow } from './types'

export const askCardId = (ask: LaneAddonAskRow) => 'lw-ask-' + encodeURIComponent(addonAskKey(ask))

export function focusAskCard(anchor: string, block: ScrollLogicalPosition = 'center') {
  const card = document.getElementById(anchor)
  card?.focus({ preventScroll: true })
  card?.scrollIntoView?.({ block })
}

interface AskCardTarget {
  readonly anchor: string
  readonly block: 'start' | 'center'
}
export type WaitingAskCards = ReadonlyMap<string, AskCardTarget>

/** The queue and the cards refresh separately. Link only one visible card to
 * one waiting request, with the same installation and answering worker. */
export function waitingAskCards(instance: LaneAddonInstanceRow, visible: readonly LaneAddonAskRow[]): WaitingAskCards {
  const links = new Map<string, AskCardTarget>()
  const host = instance.host_requests
  if (!visible.length || !isServingWorker(instance) || host?.waiting_complete !== true || host.issue) return links
  const owner = configurationOf(instance)
  if (!owner?.id.trim() || !owner.revision.trim()) return links

  const cards = new Map<string, LaneAddonAskRow | null>()
  for (const ask of visible) {
    if (ask.declaration_id === owner.id) cards.set(ask.ask_id, cards.has(ask.ask_id) ? null : ask)
  }
  const seen = new Set<string>()
  for (const { id, kind } of hostWaits(instance)) {
    if (!id) continue
    if (seen.has(id)) {
      links.delete(id)
      continue
    }
    seen.add(id)
    const ask = cards.get(id)
    if (kind !== 'operator' || !ask) continue
    const matches = ask.study
      ? 'instance_id' in ask.study && ask.study.instance_id === instance.instance_id
      : ask.addon_id === instance.addon_id && ask.answer_instance_id === instance.instance_id
    // A full form may be taller than its pane. Center just the quiz heading
    // so a notification at the top cannot cover the start of the invitation.
    if (matches) links.set(id, { anchor: askCardId(ask), block: ask.study ? 'center' : 'start' })
  }
  return links
}
