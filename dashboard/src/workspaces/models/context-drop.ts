/** The orders that come to read less at once with a change, said before it is saved. An order keeps to what the smallest of its models takes. */

import { html } from '../../lib/html'
import type { Edit } from './edit'
import { offerOf, orderNamed, type ModelOrder, type ModelSettings, type ModelStep } from './model-types'
import { useModels } from './models-view'
import { chainWords, say, tokenWords, toTokens } from './words'

export interface ContextDrop {
  readonly order: string
  /** The one Keeper the order is made for: what is lost is against the order it leaves. */
  readonly keeper: string | null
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

/** Told apart by what a person reads: two sizes in the same words are no drop. */
const isLess = (to: number, from: number): boolean => to < from && tokenWords(to) !== tokenWords(from)

/** What an order there is loses once it calls models of these sizes too. How large it is now, the server has said: every limit is in that. */
export function dropWith({ contextCap }: ModelSettings, { name, window, contextLimit }: ModelOrder, sizes: readonly number[]): ContextDrop | null {
  const to = Math.min(contextLimit ?? contextCap ?? Infinity, ...sizes)
  return sizes.length > 0 && typeof window === 'number' && isLess(to, window) ? { order: name, keeper: null, from: window, to } : null
}

/** The Keeper a new order is for, by itself. */
function onlyKeeper(before: ModelSettings, drawn: ModelSettings, { name }: ModelOrder): { readonly name: string; readonly window: number | null } | null {
  const [keeper, ...more] = drawn.keepers.filter(({ order, followsDefault }) => order === name && !followsDefault)
  if (!keeper || more.length > 0) return null
  const left = before.keepers.find((entry) => entry.name === keeper.name)?.order
  return { name: keeper.name, window: (typeof left === 'string' && orderNamed(before, left)?.window) || null }
}

/**
 * A new order is compared with the one its Keeper leaves, or else with the first model a person put in it, as far as
 * its limit lets that one read.
 */
export function contextDrops(before: ModelSettings, edit: Edit | null): readonly ContextDrop[] {
  const drawn = edit?.draw(before)
  if (!drawn) return []
  return drawn.orders.flatMap((order): readonly ContextDrop[] => {
    const was = orderNamed(before, order.name)
    const sizes = newSizes(before, drawn, was, order)
    if (was) {
      const drop = dropWith(drawn, { ...order, window: was.window }, sizes)
      return drop ? [drop] : []
    }
    const limit = order.contextLimit ?? drawn.contextCap ?? Infinity
    const [first, ...rest] = sizes.map((size) => Math.min(size, limit))
    if (first === undefined) return []
    const keeper = onlyKeeper(before, drawn, order)
    const from = keeper?.window ?? first
    const to = Math.min(first, ...rest)
    return isLess(to, from) ? [{ order: order.name, keeper: typeof keeper?.window === 'number' ? keeper.name : null, from, to }] : []
  })
}

/** `isHere` is said of the order that is being changed: it has its name on it. */
function dropWords({ order, keeper, from, to }: ContextDrop, isHere: boolean): string {
  const [was, en] = [tokenWords(from), `from ${tokenWords(from)} to ${tokenWords(to)} of context`]
  if (keeper !== null) return say(`${keeper} Keeper의 컨텍스트가 ${was}에서 ${toTokens(to)} 줄어듭니다.`, `${keeper} drops ${en}.`)
  if (isHere) return say(`순서 전체의 컨텍스트가 ${was}에서 ${toTokens(to)} 줄어듭니다.`, `The whole order drops ${en}.`)
  const name = chainWords({ kind: 'order', name: order })
  return say(`${name.ko}의 컨텍스트가 ${was}에서 ${toTokens(to)} 줄어듭니다.`, `${name.en} drops ${en}.`)
}

const manyWords = (drops: readonly ContextDrop[]): string => say(
  `순서 ${drops.length}개의 컨텍스트가 줄어듭니다: ${drops.map(({ order, from, to }) => `「${order}」 ${tokenWords(from)}에서 ${toTokens(to)}`).join(', ')}.`,
  `${drops.length} orders drop in context: ${drops.map(({ order, from, to }) => `“${order}” from ${tokenWords(from)} to ${tokenWords(to)}`).join(', ')}.`,
)

const lineOf = (line: string) => html`<p key=${line} className="mdl-reach" data-tone="rest" data-testid="models-context-drop">${line}</p>`

export const ContextDropLine = ({ drop }: { readonly drop: ContextDrop }) => lineOf(dropWords(drop, false))

export function ContextDrops({ edit }: { readonly edit: Edit | null }) {
  const { stored } = useModels()
  const drops = contextDrops(stored, edit)
  const isHere = ({ order }: ContextDrop) => edit?.target.kind === 'order' && edit.target.order === order
  const others = drops.filter((drop) => !isHere(drop))
  const lines = [
    ...drops.filter(isHere).map((drop) => dropWords(drop, true)),
    ...(others.length > 1 ? [manyWords(others)] : others.map((drop) => dropWords(drop, false))),
  ]
  return lines.map(lineOf)
}
