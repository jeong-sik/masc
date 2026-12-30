/**
 * What a pull of the hand would save, worked out from what is already read.
 *
 * A plan is a new copy of one flow, a question, or a "no". It asks no server and changes nothing, so the same plan
 * answers `refusal` for every Keeper while a hand holds a line, and is made again from the newest flows after each
 * answer.
 */

import { signalReader } from '../../../patchbay/patchbay-output-fields'
import { moduleAddrKey } from '../../../lib/patchbay-address'
import {
  cableDelivery, createEmptyPatch, judgesToolCalls, newCable, nextUniqueSlug, parseOutJack, reachedMembers, repointed,
  wakeOptionsFor,
  type PatchbayCable, type PatchbayPatch, type PatchbaySnapshot,
} from '../../../patchbay/patchbay-model'
import { clonePatch } from '../patchbay-rack-helpers'
import { eventLabel } from './event-name'
import { receiverOf, senderOf } from './jack-ends'
import { deliveredOver, flowEvents, moduleTitle, mostDeliveredFirst, offerBySender, offerEvents, sendersOf } from './lane-events'
import {
  ALREADY, conditionLabel, flowRefusal, keeperInbox, lineRefusal, refusalWords, sameDelivery, wakeLabel,
  type DeliverySettings, type LaneFacts, type LineRefusal,
} from './lane-line'
import type { MoveQuestion } from './lane-moves'
import type { LineStart } from '../../../flow-views/look'

export type AnswerKey = 'event' | 'flow' | 'manner' | 'lines'
export type Answers = Partial<Readonly<Record<AnswerKey, readonly string[]>>>

type Option = MoveQuestion['options'][number]

export interface PlanAsk {
  readonly kind: 'ask'
  readonly key: AnswerKey
  /** Earlier choices, including an event selected because it was the only one available. */
  readonly answers: Answers
  readonly text: string
  readonly confirm: MoveQuestion['confirm']
  readonly options: readonly Option[]
  /** The flow the line goes into. Null while that is not known. */
  readonly flow: string | null
}

export interface PlanNo {
  readonly kind: 'no'
  readonly words: string
}

export interface PlanSave {
  readonly kind: 'save'
  /** Null for a flow that does not exist yet. */
  readonly before: PatchbayPatch | null
  readonly next: PatchbayPatch
  /** What was done, once it is saved. */
  readonly done: string
}

export type Plan = PlanAsk | PlanNo | PlanSave

export const CHANGED_ELSEWHERE = '다른 곳에서 바뀌었습니다.'

const no = (words: string): PlanNo => ({ kind: 'no', words })

/** The one option there is, the answer that was given, or the question. */
function choose(answers: Answers, ask: Omit<PlanAsk, 'kind' | 'confirm' | 'answers'>): { readonly kind: 'chosen'; readonly id: string } | PlanAsk | PlanNo {
  const given = answers[ask.key]?.[0]
  if (given !== undefined) return ask.options.some((option) => option.id === given) ? { kind: 'chosen', id: given } : no(CHANGED_ELSEWHERE)
  const [first, second] = ask.options
  return first !== undefined && second === undefined ? { kind: 'chosen', id: first.id } : { ...ask, kind: 'ask', confirm: null, answers }
}

function refusedBy(reasons: readonly (LineRefusal | null)[]): PlanNo {
  const chosen = reasons.find(why => why?.kind === 'port' && why.reason === 'duplicate_cable')
    ?? reasons.find(why => why !== null)
  return no(chosen == null ? '보낼 이벤트가 없습니다' : refusalWords(chosen))
}

/** A new line inherits an unambiguous delivery rule. A saved choice must
 * still exist on the same flow and event when the hand answers. */
function addLine(
  patches: PatchbaySnapshot, flow: PatchbayPatch, isNew: boolean, jack: string, keeper: string, answers: Answers,
): Plan {
  const added = newCable(flow.cables, jack, keeperInbox(keeper), { fields: signalReader(patches)(jack, flow) })
  const wakes = wakeOptionsFor(added)
  const beside = flow.cables.filter((cable) => cable.fromJack === jack && cableDelivery(cable)?.kind === 'keeper'
    && wakes.some((wake) => wake.mode === cable.wake))
  const manners: { readonly settings: DeliverySettings; readonly option: Option }[] = []
  for (const cable of beside) {
    if (manners.some(({ settings }) => sameDelivery(settings, cable))) continue
    const { wake, whenFilter, excludeActor, gate } = cable
    const settings = { wake, whenFilter, excludeActor, gate }
    const id = JSON.stringify([flow.id, jack, settings])
    manners.push({ settings, option: { id, label: wakeLabel(cable), detail: conditionLabel(patches, cable) } })
  }
  let line = added
  if (manners.length > 0 || answers.manner !== undefined) {
    const chosen = choose(answers, {
      key: 'manner', text: '알리는 방식을 고르세요.', flow: flow.id,
      options: manners.map(({ option }) => option),
    })
    if (chosen.kind !== 'chosen') return chosen
    const pattern = manners.find(({ option }) => option.id === chosen.id)
    if (pattern === undefined) return no(CHANGED_ELSEWHERE)
    line = { ...added, ...pattern.settings }
  }
  const owner = parseOutJack(jack)?.owner
  const sender = owner === undefined ? '' : `${moduleTitle(patches, flow, owner)}의 `
  const said = isNew ? '새 흐름으로 이었습니다' : '이었습니다'
  return {
    kind: 'save',
    before: isNew ? null : flow,
    next: { ...(isNew ? flow : clonePatch(flow)), cables: [...flow.cables, line] },
    done: `${sender}「${eventLabel(jack)}」 이벤트를 ${keeper}에게 ${said}.${flow.enabled ? '' : ' 흐름은 꺼져 있습니다.'}`,
  }
}

function connectFlow(facts: LaneFacts, patches: PatchbaySnapshot, id: string, keeper: string, answers: Answers): Plan {
  const flow = patches.patches.find((patch) => patch.id === id)
  if (flow === undefined) return no('없는 흐름입니다')
  const refused = flowRefusal(flow)
  if (refused !== null) return no(refusalWords(refused))
  const events = flowEvents(flow, patches.outJacks).map((jack) => ({ jack, refused: lineRefusal(facts, patches, flow, flow.cables, jack, keeper) }))
  const open = events.filter((event) => event.refused === null)
  if (open.length === 0) return refusedBy(events.map((event) => event.refused))
  const event = choose(answers, {
    key: 'event', text: '보낼 이벤트를 고르세요.', flow: flow.id,
    options: offerEvents(patches, flow, [flow], open.map(({ jack }) => jack)),
  })
  return event.kind === 'chosen' ? addLine(patches, flow, false, event.id, keeper, answers) : event
}

const FRESH: PatchbayPatch = { ...createEmptyPatch('trigger-flow'), enabled: true }

type SenderPlace =
  | { readonly kind: 'existing'; readonly flows: readonly PatchbayPatch[] }
  | { readonly kind: 'new' }
  | { readonly kind: 'blocked'; readonly refused: LineRefusal | null }

/** The flows that take this event of a sender: those that carry it already, else those that hear the sender, else a new one. */
function senderPlaces(
  facts: LaneFacts, patches: PatchbaySnapshot, hearing: readonly PatchbayPatch[], jack: string, keeper: string,
): SenderPlace {
  const to = keeperInbox(keeper)
  const refusal = (flow: PatchbayPatch) => flowRefusal(flow) ?? lineRefusal(facts, patches, flow, flow.cables, jack, keeper)
  // A line in a flow that is off, and that the reader may not switch on, brings the Keeper nothing.
  const counts = (flow: PatchbayPatch) => flow.enabled || flowRefusal(flow) === null
  if (hearing.some((flow) => counts(flow) && flow.cables.some((cable) => cable.fromJack === jack && cable.toJack === to))) {
    return { kind: 'blocked', refused: ALREADY }
  }
  const carrying = hearing.filter((flow) => flow.cables.some((cable) => cable.fromJack === jack))
  for (const near of [carrying, hearing]) {
    const flows = near.filter((flow) => refusal(flow) === null)
    if (flows.length > 0) return { kind: 'existing', flows }
  }
  const sender = parseOutJack(jack)?.owner.kind
  // A gate, a branch or a walk lives inside its flow.
  if (sender === 'utility' || sender === 'walk') {
    const [nearest] = hearing
    return { kind: 'blocked', refused: nearest === undefined ? null : refusal(nearest) }
  }
  const refused = lineRefusal(facts, patches, FRESH, FRESH.cables, jack, keeper)
  return refused === null ? { kind: 'new' } : { kind: 'blocked', refused }
}

function newFlow(facts: LaneFacts, patches: PatchbaySnapshot, jack: string): PatchbayPatch {
  const taken = [
    ...patches.patches.map((patch) => patch.id), ...patches.refusedPatches.map((file) => file.idOrFile), ...facts.takenIds,
  ]
  const owner = parseOutJack(jack)?.owner
  const sender = owner === undefined ? [] : [moduleTitle(patches, null, owner)]
  return { ...FRESH, id: nextUniqueSlug(FRESH.id, taken), name: [...sender, eventLabel(jack)].join(' · ') }
}

function connectSender(facts: LaneFacts, patches: PatchbaySnapshot, key: string, keeper: string, answers: Answers): Plan {
  const sender = sendersOf(patches).get(key)
  const events = (sender?.events ?? []).map((jack) =>
    ({ jack, ...senderPlaces(facts, patches, sender?.flows ?? [], jack, keeper) }))
  const open = events.filter((event) => event.kind !== 'blocked')
  if (open.length === 0) return refusedBy(events.flatMap((event) => event.kind === 'blocked' ? [event.refused] : []))
  const event = choose(answers, {
    key: 'event', text: '보낼 이벤트를 고르세요.', flow: null,
    options: offerEvents(patches, null, patches.patches, open.map(({ jack }) => jack)),
  })
  if (event.kind !== 'chosen') return event
  const place = open.find(({ jack }) => jack === event.id)
  if (place === undefined) return no(CHANGED_ELSEWHERE)
  if (place.kind === 'new') {
    if (answers.flow !== undefined || answers.manner !== undefined) return no(CHANGED_ELSEWHERE)
    return addLine(patches, newFlow(facts, patches, event.id), true, event.id, keeper, answers)
  }
  const chosen = choose({ ...answers, event: [event.id] }, {
    key: 'flow', text: '이을 흐름을 고르세요.', flow: null,
    options: place.flows.map(flow => ({ flow, delivered: deliveredOver(flow.cables) }))
      .sort((a, b) => Number(b.flow.enabled) - Number(a.flow.enabled) || mostDeliveredFirst(a.delivered, b.delivered))
      .map(({ flow }) => {
        const title = flow.name.trim()
        const detail = [title ? flow.id : null, flow.enabled ? null : '꺼짐'].filter(Boolean).join(' · ')
        return { id: flow.id, label: title || flow.id, detail: detail || null }
      }),
  })
  if (chosen.kind !== 'chosen') return chosen
  const flow = place.flows.find((candidate) => candidate.id === chosen.id)
  return flow === undefined ? no(CHANGED_ELSEWHERE) : addLine(patches, flow, false, event.id, keeper, answers)
}

function readRefusal(facts: LaneFacts): PlanNo {
  return no(facts.canWrite ? '흐름을 읽지 못했습니다' : '읽기 전용입니다')
}

export function planConnect(facts: LaneFacts, from: LineStart, keeper: string, answers: Answers): Plan {
  if (!facts.canWrite || facts.patches === null) return readRefusal(facts)
  return from.kind === 'flow'
    ? connectFlow(facts, facts.patches, from.id, keeper, answers)
    : connectSender(facts, facts.patches, from.key, keeper, answers)
}

const NAMED_EVENTS = 3

/** The events of these lines, each once. The first few by name. */
function eventsOf(cables: readonly PatchbayCable[]): string {
  const names = [...new Set(cables.map(cable => cable.fromJack))].map(eventLabel)
  const rest = names.length - NAMED_EVENTS
  return `${names.slice(0, NAMED_EVENTS).map((name) => `「${name}」`).join(', ')}${rest > 0 ? ` 외 ${rest}개` : ''}`
}

/** The flow and those of its lines that end at one module, or why there are none to take. */
function linesAt(facts: LaneFacts, id: string, end: string):
  PlanNo | { readonly kind: 'lines'; readonly patches: PatchbaySnapshot; readonly flow: PatchbayPatch; readonly lines: readonly PatchbayCable[] } {
  const { patches } = facts
  if (!facts.canWrite || patches === null) return readRefusal(facts)
  const flow = patches.patches.find((patch) => patch.id === id)
  if (flow === undefined) return no('없는 흐름입니다')
  const refused = flowRefusal(flow)
  if (refused !== null) return no(refusalWords(refused))
  const target = (cable: PatchbayCable) => receiverOf(cable.toJack)
  const lines = flow.cables.filter((cable) => {
    const at = target(cable)
    return at !== null && moduleAddrKey(at) === end
  })
  if (lines.length > 0) return { kind: 'lines', patches, flow, lines }
  const grouped = flow.cables.some((cable) => {
    const at = target(cable)
    const group = at?.kind === 'group' ? patches.groups.find(({ id: groupId }) => groupId === at.id) : undefined
    return group !== undefined
      && reachedMembers(cable, group.members).some(({ name }) => moduleAddrKey({ kind: 'keeper', name }) === end)
  })
  return no(grouped ? '그룹으로 받습니다' : '선이 없습니다')
}

/** The lines the person means: the only one, or those they ticked. */
function pickLines(
  patches: PatchbaySnapshot, flow: PatchbayPatch, open: readonly PatchbayCable[], answers: Answers, text: string, confirm: string,
): PlanAsk | PlanNo | { readonly kind: 'picked'; readonly lines: readonly PatchbayCable[] } {
  if (open.length > 1 && answers.lines === undefined) {
    return {
      kind: 'ask', key: 'lines', text, confirm, flow: flow.id, answers,
      options: offerBySender(patches, flow, open.map((cable) =>
        ({ id: cable.id, jack: cable.fromJack, cables: [cable], detail: wakeLabel(cable) }))),
    }
  }
  const ids = new Set(answers.lines ?? open.map((cable) => cable.id))
  const lines = open.filter((cable) => ids.has(cable.id))
  return lines.length < ids.size ? no(CHANGED_ELSEWHERE) : { kind: 'picked', lines }
}

export function planMove(facts: LaneFacts, id: string, end: string, keeper: string, answers: Answers): Plan {
  const at = linesAt(facts, id, end)
  if (at.kind === 'no') return at
  if (end === moduleAddrKey({ kind: 'keeper', name: keeper })) return no(refusalWords(ALREADY))
  const { patches, flow } = at
  const lines = at.lines.map((cable) => ({
    cable, refused: lineRefusal(facts, patches, flow, flow.cables.filter((other) => other !== cable), cable.fromJack, keeper),
  }))
  const open = lines.filter((line) => line.refused === null).map((line) => line.cable)
  if (open.length === 0) return refusedBy(lines.map((line) => line.refused))
  const picked = pickLines(patches, flow, open, answers, '옮길 선을 고르세요.', '옮기기')
  if (picked.kind !== 'picked') return picked
  const moved = picked.lines
  if (new Set(moved.map((cable) => cable.fromJack)).size < moved.length) return no('같은 이벤트는 선 하나로만 받습니다')
  const toJack = keeperInbox(keeper)
  const left = lines.length - open.length
  return {
    kind: 'save',
    before: flow,
    next: { ...clonePatch(flow), cables: flow.cables.map((cable) => (moved.includes(cable) ? repointed(cable, toJack) : cable)) },
    done: `${eventsOf(moved)} 선을 ${keeper}에게 옮겼습니다.${left > 0 ? ` 옮길 수 없는 선 ${left}개는 그대로입니다.` : ''}`,
  }
}

export function planUnplug(facts: LaneFacts, id: string, from: string, to: string, answers: Answers): Plan {
  const at = linesAt(facts, id, to)
  if (at.kind === 'no') return at
  const { patches, flow } = at
  const lines = at.lines.filter((cable) => {
    const sender = senderOf(cable.fromJack)
    return sender !== null && moduleAddrKey(sender) === from
  })
  if (lines.length === 0) return no('선이 없습니다')
  const picked = pickLines(patches, flow, lines, answers, '뗄 선을 고르세요.', '떼기')
  if (picked.kind !== 'picked') return picked
  const cables = flow.cables.filter((cable) => !picked.lines.includes(cable))
  const target = receiverOf(lines[0]?.toJack ?? '')
  const receiver = target === null ? '' : `${moduleTitle(patches, flow, target)}에 이은 `
  return {
    kind: 'save',
    before: flow,
    next: { ...clonePatch(flow), cables },
    done: `${receiver}${eventsOf(picked.lines)} 선을 뗐습니다.`,
  }
}

export function planSwitch(facts: LaneFacts, id: string, on: boolean): Plan {
  if (!facts.canWrite || facts.patches === null) return readRefusal(facts)
  const flow = facts.patches.patches.find((patch) => patch.id === id)
  if (flow === undefined) return no('없는 흐름입니다')
  const refused = flowRefusal(flow)
  if (refused !== null) return no(refusalWords(refused))
  if (flow.enabled === on) return no(on ? '이미 켜져 있습니다' : '이미 꺼져 있습니다')
  const rules = (flow.outsideText?.length ?? 0) > 0
  if (!on && rules && flow.cables.length === 0) return no('승인 규칙만 있는 흐름은 끄지 않습니다')
  const stops = [...(rules ? ['승인 규칙도 멈췄습니다.'] : []), ...(flow.cables.some(judgesToolCalls) ? ['심판이 도구 호출을 판정하지 않습니다.'] : [])]
  return {
    kind: 'save',
    before: flow,
    next: { ...clonePatch(flow), enabled: on },
    done: on ? '흐름을 켰습니다.' : ['흐름을 껐습니다.', ...stops].join(' '),
  }
}
