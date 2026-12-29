/** A word that somebody leaves on a draft goes to the Keeper that drew it, as an ordinary message of that person. Whether it
 *  went is written down nowhere here: the message has the number of the word, and the Keeper's queue says what became of it. */

import { signal, type ReadonlySignal, type Signal } from '@preact/signals-react'
import { useEffect } from 'react'
import { DEFAULT_POST_TIMEOUT_MS } from '../../config/constants'
import type { KeeperOperationState } from '../../lib/keeper-chat-stream-contract'
import { err, ok, type Result } from '../../lib/result'
import { pushShellToast } from '../../shell/shell-state'
import { notifySubmission } from '../keepers/chat-pending-submissions'
import { cancelQueuedChatOperation } from '../keepers/chat-queue-api'
import { readChatOperation } from '../keepers/chat-reply-journal'
import { acceptedReplyState } from '../keepers/chat-stream-notices'
import { enqueueKeeperChat } from '../keepers/chat-submit'
import type { Pin, Round } from './design-answers'
import type { Board } from './design-board'
import type { Counter } from './design-hand-in'
import { placeOf, type Tell } from './design-pins'
import { isClosed, type Design, type DesignStore } from './design-store'

/** How far a word has come on its way to one Keeper. */
type Delivery =
  | { readonly kind: 'unread' | 'sending' }
  | { readonly kind: 'sent'; readonly state: KeeperOperationState }
  /** The Keeper does not have it. `say` is why it was not taken. */
  | { readonly kind: 'unsent'; readonly say?: string }
  /** Nothing says whether the Keeper has it. */
  | { readonly kind: 'unsure' }

export interface Mail {
  /** The question whose answer a word on this draft goes along with: one that waits, and was asked before the word was left. */
  joins(design: Design, draft: number, leftAt?: number): Round | undefined
  /** How far this word has come. */
  of(keeper: string, design: string, pin: Pin): ReadonlySignal<Delivery>
  /** Asks the Keeper's queue what became of it. */
  look(keeper: string, design: string, pin: Pin): Promise<void>
  send(keeper: string, design: string, pin: Pin): Promise<Delivery>
  /** Sends a word as soon as it is left, unless it goes along with an answer, and tells the person what came of it. */
  readonly tell: Tell
  /** Those of these words that no message brings to a Keeper. */
  unsent(design: Design, pins: readonly Pin[]): Promise<Result<readonly Pin[], string>>
  /** The word is gone from the picture. So is the message, unless the Keeper began to read it. */
  takeBack(design: string, pin: Pin): Promise<void>
}

/** The Keeper that drew this draft, or the one whose design it is when that Keeper may not see it any more. */
function recipientOf({ owner, readers, drafts }: Design, n: number): string {
  const who = drafts.find(draft => draft.n === n)?.who
  return who !== undefined && readers.includes(who) ? who : owner
}

/** The same word is the same message, however often it is sent. */
const messageId = (design: string, { id, at }: Pin) => `design-word.${design}.${id}.${at}`
const messageOf = (design: string, pin: Pin) => `Design Studio 시안에 남긴 말입니다. ${placeOf(design, pin)}\n\n${pin.say}`

/** Whether the Keeper has read this message, or will. */
function isHeard(state: KeeperOperationState): boolean {
  switch (state) {
    case 'Queued':
    case 'Running':
    case 'Succeeded': return true
    case 'Failed':
    case 'Cancelled': return false
  }
}

/** Whether the message of a word brings it to the Keeper. What was seen here before counts only for whoever may not ask any more. */
function brings(found: Awaited<ReturnType<typeof readChatOperation>>, before: Delivery): boolean | 'unsure' {
  if (found.ok) return isHeard(found.value.state)
  if (found.error.kind === 'not_found') return false
  if (found.error.kind !== 'forbidden') return 'unsure'
  // Giving an answer and reading a Keeper's conversation have separate permissions.
  return before.kind === 'sent' && isHeard(before.state)
}

function saysOf(keeper: string, delivery: Delivery): string | null {
  switch (delivery.kind) {
    case 'unread': return null
    case 'sending': return `${keeper}에게 보내고 있습니다.`
    case 'sent': return [`${keeper}에게 보냈습니다.`, acceptedReplyState(delivery.state).detail].filter(Boolean).join(' ')
    case 'unsent': return delivery.say === undefined ? null : `${keeper}에게 보내지 못했습니다. ${delivery.say}`
    case 'unsure': return `${keeper}에게 갔는지 확인하지 못했습니다.`
  }
}

/** `available` says whether the person who left the words still looks at this board. */
export function openMail(store: DesignStore, counter: Counter, available: () => boolean): Mail {
  const deliveries = new Map<string, Signal<Delivery>>()
  const underWay = new Map<Signal<Delivery>, Promise<Delivery>>()
  function deliveryOf(keeper: string, design: string, pin: Pin): Signal<Delivery> {
    const key = JSON.stringify([keeper, messageId(design, pin)])
    const had = deliveries.get(key)
    if (had !== undefined) return had
    const delivery = signal<Delivery>({ kind: 'unread' })
    deliveries.set(key, delivery)
    return delivery
  }

  const joins: Mail['joins'] = (design, draft, leftAt = Infinity) => design.rounds.find(round =>
    !isClosed(round) && round.order.includes(draft) && round.at <= leftAt && counter.takes(round))

  async function post(keeper: string, design: string, pin: Pin): Promise<Delivery> {
    const operationId = messageId(design, pin)
    const answer = await enqueueKeeperChat({
      keeper, operationId, message: messageOf(design, pin), mode: { kind: 'queue' }, signal: AbortSignal.timeout(DEFAULT_POST_TIMEOUT_MS),
    })
    if (answer.accepted) {
      notifySubmission(keeper, ['queue', 'waiting'])
      return { kind: 'sent', state: answer.state }
    }
    if (answer.rejected) return { kind: 'unsent', say: answer.error }
    // The queue may have it all the same: the answer was lost, or it was there before.
    const found = await readChatOperation(keeper, operationId)
    return found.ok ? { kind: 'sent', state: found.value.state } : { kind: 'unsure' }
  }

  function send(keeper: string, design: string, pin: Pin): Promise<Delivery> {
    const delivery = deliveryOf(keeper, design, pin)
    const had = underWay.get(delivery)
    if (had !== undefined) return had
    delivery.value = { kind: 'sending' }
    const sending = post(keeper, design, pin).then((became) => {
      underWay.delete(delivery)
      delivery.value = became
      return became
    })
    underWay.set(delivery, sending)
    return sending
  }

  return {
    joins, send,
    of: deliveryOf,
    async look(keeper, design, pin) {
      const delivery = deliveryOf(keeper, design, pin)
      const before = delivery.peek()
      if (before.kind === 'sending') return
      const found = await readChatOperation(keeper, messageId(design, pin))
      // The person may have sent it meanwhile.
      if (delivery.peek() !== before) return
      if (found.ok) delivery.value = { kind: 'sent', state: found.value.state }
      else if (found.error.kind === 'not_found') {
        if (before.kind !== 'unsent') delivery.value = { kind: 'unsent' }
      // Whoever may not read this conversation may not send to it either. What went before that is not known here.
      } else if (before.kind === 'unread') delivery.value = { kind: found.error.kind === 'forbidden' ? 'unsent' : 'unsure' }
    },
    async tell(name, pin) {
      const known = store.design(name).peek()
      if (known.kind !== 'known') return false
      if (joins(known.value, pin.draft, pin.at) !== undefined) return true
      const keeper = recipientOf(known.value, pin.draft)
      const became = await send(keeper, name, pin)
      const say = saysOf(keeper, became)
      if (available() && say !== null) {
        if (became.kind !== 'sent') pushShellToast(say, became.kind === 'unsure' ? 'warning' : 'error')
        // One that the Keeper is done with was sent before, and only the answer to that had been lost.
        else if (became.state === 'Queued' || became.state === 'Running') pushShellToast(say, 'success')
      }
      return became.kind !== 'unsure'
    },
    async unsent(design, pins) {
      const looked = await Promise.all(pins.map(async (pin) => {
        const keeper = recipientOf(design, pin.draft)
        const delivery = deliveryOf(keeper, design.design, pin)
        await underWay.get(delivery)
        const found = await readChatOperation(keeper, messageId(design.design, pin))
        return { pin, keeper, brought: brings(found, delivery.peek()) }
      }))
      const unsure = looked.find(({ brought }) => brought === 'unsure')
      if (unsure !== undefined) return err(`${unsure.keeper}에게 보낸 말을 확인하지 못했습니다. 다시 맡겨 주세요.`)
      return ok(looked.flatMap(({ pin, brought }) => (brought ? [] : [pin])))
    },
    async takeBack(name, pin) {
      const known = store.design(name).peek()
      if (known.kind !== 'known') return
      const keeper = recipientOf(known.value, pin.draft)
      const delivery = deliveryOf(keeper, name, pin)
      const { kind } = await (underWay.get(delivery) ?? delivery.peek())
      if (kind === 'unsent') return
      const cancelled = await cancelQueuedChatOperation(keeper, messageId(name, pin))
      if (cancelled.ok) notifySubmission(keeper, ['queue', 'waiting'])
      else if (cancelled.error.kind !== 'not_found'
        && (cancelled.error.kind !== 'forbidden' || kind !== 'unread') && available()) {
        pushShellToast(cancelled.error.kind === 'conflict_cas'
          ? `${keeper}에게 이미 전해진 말입니다. 그림에서만 뺐습니다.`
          : `${keeper}에게 보낸 말을 취소했는지 확인하지 못했습니다.`, 'warning')
      }
    },
  }
}

/** The Keeper that hears at once of a word left on this draft. `null` while it goes along with an answer. */
export function hearerOf({ store, mail }: Board, design: string, draft: number): string | null {
  const known = store.design(design).value
  return known.kind === 'known' && mail.joins(known.value, draft) === undefined ? recipientOf(known.value, draft) : null
}

/** What became of a word that the studio keeps. */
export interface Standing {
  readonly say: string | null
  /** The Keeper whose conversation has it. */
  readonly heardBy?: string
  /** Sends it to a Keeper that is not known to have it. */
  readonly offer?: { readonly keeper: string; send(): void }
}

export function useStanding({ store, mail }: Board, name: string, pin: Pin | null): Standing {
  const known = store.design(name).value
  const design = known.kind === 'known' ? known.value : null
  const round = design !== null && pin !== null ? mail.joins(design, pin.draft, pin.at) : undefined
  const keeper = design !== null && pin !== null ? recipientOf(design, pin.draft) : null
  useEffect(() => { if (keeper !== null && pin !== null) void mail.look(keeper, name, pin) }, [mail, keeper, name, pin])
  if (design === null || pin === null || keeper === null) return { say: null }
  const delivery = mail.of(keeper, name, pin).value
  const say = saysOf(keeper, delivery)
  if (round !== undefined && (delivery.kind === 'unsent' || (delivery.kind === 'sent' && !isHeard(delivery.state)))) {
    return { say: `물음 ${round.round}의 답을 맡기면 함께 갑니다.` }
  }
  if (round !== undefined && delivery.kind === 'unsure') return { say }
  switch (delivery.kind) {
    case 'unread':
    case 'sending': return { say }
    case 'sent': return { say, heardBy: keeper }
    case 'unsent':
    case 'unsure': {
      // Whoever answered may have said it there.
      const answered = design.rounds.find(({ order, at, answer }) =>
        answer !== null && order.includes(pin.draft) && at <= pin.at && pin.at <= answer.at)
      return {
        say: say ?? (answered === undefined ? null : `물음 ${answered.round}에 답하기 전에 남긴 말입니다.`),
        offer: { keeper, send: () => void mail.send(keeper, name, pin) },
      }
    }
  }
}
