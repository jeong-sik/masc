/** The orders that come to read less at once with a change, said before it is saved. An order keeps to what the smallest of its models takes. */

import { html } from '../../lib/html'
import type { Edit } from './edit'
import { offerOf, orderNamed, type ModelOrder, type ModelSettings, type ModelStep } from './model-types'
import { useModels } from './models-view'
import { chainWords, say, tokenWords } from './words'

export interface ContextDrop {
  readonly order: string
  readonly from: number
  readonly to: number
}

/** The sizes of the models that are new in the order, or whose own size is another than before. */
function newSizes(before: ModelSettings, drawn: ModelSettings, was: ModelOrder | undefined, order: ModelOrder): readonly number[] {
  const sizeIn = (settings: ModelSettings, { service, model }: ModelStep) => offerOf(settings, service, model)?.window
  return order.steps.flatMap((step) => {
    const size = sizeIn(drawn, step)
    const isThere = was?.steps.some(({ service, model }) => service === step.service && model === step.model) && sizeIn(before, step) === size
    return typeof size !== 'number' || isThere ? [] : [size]
  })
}

/**
 * How large the context of an order is now, the server has said: every limit is in that. A new order has the first
 * model a person put in it to compare with, as far as its limit lets that one read.
 */
export function contextDrops(before: ModelSettings, edit: Edit | null): readonly ContextDrop[] {
  const drawn = edit?.draw(before)
  if (!drawn) return []
  return drawn.orders.flatMap((order): readonly ContextDrop[] => {
    const was = orderNamed(before, order.name)
    const limit = order.contextLimit ?? drawn.contextCap ?? Infinity
    const [first, ...rest] = newSizes(before, drawn, was, order).map((size) => Math.min(size, limit))
    if (first === undefined) return []
    const from = was ? was.window : first
    const to = Math.min(first, ...rest)
    return typeof from === 'number' && to < from && tokenWords(to) !== tokenWords(from) ? [{ order: order.name, from, to }] : []
  })
}

export function ContextDrops({ edit }: { readonly edit: Edit | null }) {
  const { stored } = useModels()
  return contextDrops(stored, edit).map(({ order, from, to }) => {
    const isIt = edit?.target.kind === 'order' && edit.target.order === order
    const { ko, en } = chainWords({ kind: 'order', name: order })
    return html`<p key=${order} className="mdl-reach" data-tone="rest" data-testid="models-context-drop">${isIt
      ? say(
          `순서 전체의 컨텍스트가 ${tokenWords(from)}에서 ${tokenWords(to)}로 줄어듭니다.`,
          `The whole order drops from ${tokenWords(from)} to ${tokenWords(to)} of context.`,
        )
      : say(
          `${ko} 전체의 컨텍스트가 ${tokenWords(from)}에서 ${tokenWords(to)}로 줄어듭니다.`,
          `The whole of ${en} drops from ${tokenWords(from)} to ${tokenWords(to)} of context.`,
        )}</p>`
  })
}
