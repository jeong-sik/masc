/** The orders that come to read less at once with a change, said before it is saved. An order keeps to what the smallest of its models takes. */

import type { BilingualCopy } from '../../lib/copy'
import { html } from '../../lib/html'
import type { Edit } from './edit'
import { accountsFor, offerOf, orderNamed, type ModelOrder, type ModelSettings, type ModelStep } from './model-types'
import { useModels } from './models-view'
import { chainWords, say, tokenWords, toTokens } from './words'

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
 * leaves one, the first model a person put in it is what the others are compared with, as far as its limit lets that
 * one read.
 */
function dropAnew(before: ModelSettings, drawn: ModelSettings, order: ModelOrder): ContextDrop | null {
  const [first, ...rest] = newSizes(before, drawn, undefined, order).map((size) => Math.min(size, limitOf(drawn, order)))
  if (first === undefined) return null
  const to = Math.min(first, ...rest)
  const movers = drawn.keepers.filter((keeper) => keeper.order === order.name).map(({ name }) => name)
  const left = before.keepers.flatMap((keeper) => {
    const window = movers.includes(keeper.name) && typeof keeper.order === 'string' ? orderNamed(before, keeper.order)?.window : null
    return typeof window === 'number' ? [window] : []
  })
  if (left.length === 0) return isLess(to, first) ? { order: order.name, keepers: null, from: first, to } : null
  const lost = left.filter((window) => isLess(to, window))
  const [from] = lost
  if (from === undefined) return null
  const [only = null] = movers.length === 1 ? movers : []
  return { order: order.name, keepers: { only, count: movers.length, losing: lost.length }, from: lost.every((window) => window === from) ? from : null, to }
}

export function contextDrops(before: ModelSettings, edit: Edit | null): readonly ContextDrop[] {
  const drawn = edit?.draw(before)
  if (!drawn) return []
  return drawn.orders.flatMap((order) => {
    const was = orderNamed(before, order.name)
    return (was ? dropWith(drawn, { ...order, window: was.window }, newSizes(before, drawn, was, order)) : dropAnew(before, drawn, order)) ?? []
  })
}

/** Whose context it is. */
function whoWords({ order, keepers }: ContextDrop, isHere: boolean): BilingualCopy {
  if (keepers === null) {
    // On the card of the order its name is there already.
    if (isHere) return { ko: '순서 전체', en: 'The whole order drops' }
    const { ko, en } = chainWords({ kind: 'order', name: order })
    return { ko, en: `${en} drops` }
  }
  const { only, count, losing } = keepers
  if (only !== null) return { ko: `${only} Keeper`, en: `${only} drops` }
  return losing === count
    ? { ko: `Keeper ${count}명`, en: `${count} Keepers drop` }
    : { ko: `Keeper ${count}명 가운데 ${losing}명`, en: `${losing} of ${count} Keepers ${losing === 1 ? 'drops' : 'drop'}` }
}

function dropWords(drop: ContextDrop, isHere: boolean): string {
  const { ko, en } = whoWords(drop, isHere)
  const { from, to } = drop
  return from === null
    ? say(`${ko}의 컨텍스트가 ${toTokens(to)} 줄어듭니다.`, `${en} to ${tokenWords(to)} of context.`)
    : say(`${ko}의 컨텍스트가 ${tokenWords(from)}에서 ${toTokens(to)} 줄어듭니다.`, `${en} from ${tokenWords(from)} to ${tokenWords(to)} of context.`)
}

function manyWords(drops: readonly ContextDrop[]): string {
  const each = drops.map(({ order, from, to }) => (from === null
    ? { ko: `「${order}」 ${toTokens(to)}`, en: `“${order}” to ${tokenWords(to)}` }
    : { ko: `「${order}」 ${tokenWords(from)}에서 ${toTokens(to)}`, en: `“${order}” from ${tokenWords(from)} to ${tokenWords(to)}` }))
  return say(
    `순서 ${drops.length}개의 컨텍스트가 줄어듭니다: ${each.map(({ ko }) => ko).join(', ')}.`,
    `${drops.length} orders drop in context: ${each.map(({ en }) => en).join(', ')}.`,
  )
}

const lineOf = (line: string) => html`<p key=${line} className="mdl-reach mdl-drop" data-tone="rest" data-testid="models-context-drop">${line}</p>`

/** One drop, with the name of its order. */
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
