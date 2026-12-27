/** The orders that come to read less at once with a change, said before it is saved. An order keeps to what the smallest of its models takes. */

import { resolveCopy, type BilingualCopy } from '../../lib/copy'
import { html } from '../../lib/html'
import type { Edit } from './edit'
import { accountsFor, offerOf, orderNamed, type ModelOrder, type ModelSettings, type ModelStep } from './model-types'
import { useModels } from './models-view'
import { chainWords, tokenWords, toTokens } from './words'

/** The Keepers that move to a new order, against the orders they leave. */
interface Movers {
  /** The name of the only one, `null` when there are more. */
  readonly only: string | null
  readonly count: number
  /** How many of them read less than before. */
  readonly losing: number
}

export interface ContextDrop {
  readonly order: string
  /** `null` when it is said of the order itself. */
  readonly keepers: Movers | null
  /** `null` when those who lose come from different sizes. */
  readonly from: number | null
  readonly to: number
}

/** Told apart by what a person reads: two sizes in the same words are no drop. */
const isLess = (to: number, from: number): boolean => to < from && tokenWords(to) !== tokenWords(from)

/** The most an order can read, whatever its models take. */
const limitOf = ({ contextCap }: ModelSettings, { contextLimit }: ModelOrder): number => contextLimit ?? contextCap ?? Infinity

/** Whether an account is on to call it: without one the server leaves the step out when it sizes the order. */
const isCalled = (settings: ModelSettings, { service, ownAccounts }: ModelStep): boolean =>
  accountsFor(settings, service, ownAccounts).some(({ enabled }) => enabled)

/** The sizes of the models that are new in the order, or whose own size is another than before. */
function newSizes(before: ModelSettings, drawn: ModelSettings, was: ModelOrder | undefined, order: ModelOrder): readonly number[] {
  const sizeIn = (settings: ModelSettings, { service, model }: ModelStep) => offerOf(settings, service, model)?.window
  return order.steps.flatMap((step) => {
    const size = sizeIn(drawn, step)
    const isThere = sizeIn(before, step) === size
      && was?.steps.some((entry) => entry.service === step.service && entry.model === step.model && isCalled(before, entry))
    return typeof size !== 'number' || isThere || !isCalled(drawn, step) ? [] : [size]
  })
}

/** What an order there is loses once it calls models of these sizes too. How large it is now, the server has said: every limit is in that. */
export function dropWith(settings: ModelSettings, order: ModelOrder, sizes: readonly number[]): ContextDrop | null {
  const { name, window } = order
  const to = Math.min(limitOf(settings, order), ...sizes)
  return sizes.length > 0 && typeof window === 'number' && isLess(to, window) ? { order: name, keepers: null, from: window, to } : null
}

/**
 * What is lost with a new order. The Keepers that move to it are compared with the orders they leave. Where nobody
 * leaves one, the first model a person put in it is what the others are compared with while they choose, as far as its
 * limit lets that one read. Once it is saved nothing has dropped: the order was never larger.
 */
function dropAnew(before: ModelSettings, drawn: ModelSettings, order: ModelOrder, isSaved: boolean): ContextDrop | null {
  const [first, ...rest] = newSizes(before, drawn, undefined, order).map((size) => Math.min(size, limitOf(drawn, order)))
  if (first === undefined) return null
  const to = Math.min(first, ...rest)
  const movers = drawn.keepers.filter((keeper) => keeper.order === order.name).map(({ name }) => name)
  const left = before.keepers.flatMap((keeper) => {
    const window = movers.includes(keeper.name) && typeof keeper.order === 'string' ? orderNamed(before, keeper.order)?.window : null
    return typeof window === 'number' ? [window] : []
  })
  if (left.length === 0) return !isSaved && isLess(to, first) ? { order: order.name, keepers: null, from: first, to } : null
  const lost = left.filter((window) => isLess(to, window))
  const [from] = lost
  if (from === undefined) return null
  const [only = null] = movers.length === 1 ? movers : []
  return { order: order.name, keepers: { only, count: movers.length, losing: lost.length }, from: lost.every((window) => window === from) ? from : null, to }
}

/** The order as it was, under the name it had then. A change of its name writes both names. */
function wasOf(before: ModelSettings, { target, also = [] }: Edit, name: string): ModelOrder | undefined {
  const isRenamed = target.kind === 'order_name' && also.some((part) => part.kind === 'order_name' && part.order === name)
  return orderNamed(before, isRenamed ? target.order : name)
}

/** What a change takes: before it is saved, and once it is. */
export function contextDrops(before: ModelSettings, edit: Edit | null, isSaved = false): readonly ContextDrop[] {
  const drawn = edit?.draw(before)
  if (!edit || !drawn) return []
  return drawn.orders.flatMap((order) => {
    const was = wasOf(before, edit, order.name)
    return (was ? dropWith(drawn, { ...order, window: was.window }, newSizes(before, drawn, was, order)) : dropAnew(before, drawn, order, isSaved)) ?? []
  })
}

/**
 * The order that reads less. Of Keepers it is said as the order they go by: one with a limit of its own reads no more
 * than that, and the settings here do not say which have one.
 */
function whoWords({ order, keepers }: ContextDrop, isHere: boolean): BilingualCopy {
  if (keepers === null) {
    // On the card of the order, and after what was done to it, its name is there already.
    return isHere ? { ko: '순서 전체', en: 'The whole order' } : chainWords({ kind: 'order', name: order })
  }
  const { only, count, losing } = keepers
  if (only !== null) return { ko: `${only} Keeper가 쓰는 순서`, en: `The order that ${only} uses` }
  return losing === count
    ? { ko: `Keeper ${count}명이 쓰는 순서`, en: `The order that ${count} Keepers use` }
    : { ko: `Keeper ${count}명 가운데 ${losing}명이 쓰는 순서`, en: `The order that ${losing} of ${count} Keepers ${losing === 1 ? 'uses' : 'use'}` }
}

/** What it does to it: before the save, and once it is saved. */
const fallWords = (isSaved: boolean, isMany: boolean): BilingualCopy =>
  (isSaved ? { ko: '줄었습니다', en: 'dropped' } : { ko: '줄어듭니다', en: isMany ? 'drop' : 'drops' })

function dropWords(drop: ContextDrop, isHere: boolean, isSaved: boolean): BilingualCopy {
  const { from, to } = drop
  const who = whoWords(drop, isHere)
  const fall = fallWords(isSaved, false)
  return from === null
    ? { ko: `${who.ko}의 컨텍스트가 ${toTokens(to)} ${fall.ko}.`, en: `${who.en} ${fall.en} to ${tokenWords(to)} of context.` }
    : { ko: `${who.ko}의 컨텍스트가 ${tokenWords(from)}에서 ${toTokens(to)} ${fall.ko}.`, en: `${who.en} ${fall.en} from ${tokenWords(from)} to ${tokenWords(to)} of context.` }
}

function manyWords(drops: readonly ContextDrop[], isSaved: boolean): BilingualCopy {
  const fall = fallWords(isSaved, true)
  const each = drops.map(({ order, from, to }) => (from === null
    ? { ko: `「${order}」 ${toTokens(to)}`, en: `“${order}” to ${tokenWords(to)}` }
    : { ko: `「${order}」 ${tokenWords(from)}에서 ${toTokens(to)}`, en: `“${order}” from ${tokenWords(from)} to ${tokenWords(to)}` }))
  return {
    ko: `순서 ${drops.length}개의 컨텍스트가 ${fall.ko}: ${each.map(({ ko }) => ko).join(', ')}.`,
    en: `${drops.length} orders ${fall.en} in context: ${each.map(({ en }) => en).join(', ')}.`,
  }
}

/** The same in sentences. */
export function dropsSaid(before: ModelSettings, edit: Edit | null, isSaved: boolean): readonly BilingualCopy[] {
  const drops = contextDrops(before, edit, isSaved)
  const isHere = ({ order }: ContextDrop) => edit?.target.kind === 'order' && edit.target.order === order
  const others = drops.filter((drop) => !isHere(drop))
  return [
    ...drops.filter(isHere).map((drop) => dropWords(drop, true, isSaved)),
    ...(others.length > 1 ? [manyWords(others, isSaved)] : others.map((drop) => dropWords(drop, false, isSaved))),
  ]
}

/** What the Keepers that move with a change lose, to be read before it is saved. */
export const movesSaid = (before: ModelSettings, edit: Edit): readonly BilingualCopy[] =>
  contextDrops(before, edit).filter(({ keepers }) => keepers !== null).map((drop) => dropWords(drop, true, false))

const lineOf = (words: BilingualCopy) => html`<p key=${words.en} className="mdl-reach mdl-drop" data-tone="rest" data-testid="models-context-drop">${resolveCopy(words)}</p>`

/** One drop, with the name of its order. */
export const ContextDropLine = ({ drop }: { readonly drop: ContextDrop }) => lineOf(dropWords(drop, false, false))

export function ContextDrops({ edit }: { readonly edit: Edit | null }) {
  const { stored } = useModels()
  return dropsSaid(stored, edit, false).map(lineOf)
}
