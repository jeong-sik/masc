/** Turns what the Lanes screen has read into what a look draws, and keeps its hands: the scene, the clock, the moves. */

import { useSignal, type ReadonlySignal } from '@preact/signals-react'
import { useCallback, useEffect, useLayoutEffect, useMemo, useRef, useState } from 'react'
import { authSession } from '../../../core/auth'
import { observerStreamLost } from '../../../core/observer'
import type { Observed } from '../../../core/resource-cache'
import { html } from '../../../lib/html'
import { nowMs1sSignal, useNowMs1sTicker } from '../../../lib/now-signal'
import { hitlSourceStatus, hostDiskReading, pendingAsks } from '../../../shell/shell-state'
import { isWaitingUnavailable } from '../../keepers/turn-context'
import { useKeeperTurnsObservation, useTurnHeldAt } from '../../keepers/turn-elapsed'
import type { FlowRead } from '../lanes-flows-view'
import type { PatchbayTransport } from '../../../patchbay/patchbay-relay'
import { LOOKS, type LookId } from '../../../flow-views/catalogue'
import { keptFlowTints, tintFlows } from './flow-tints'
import { laneMovesFor } from './lane-hand'
import type { LaneMoves } from './lane-moves'
import { useKeeperNames } from './keeper-names'
import { useCandles } from './look-candles'
import { LookFrame } from './look-frame'
import { filterCount, type PictureFilters } from './look-filters'
import { answerTroubles, flowTrouble, lineOf, sourceTrouble } from './look-line'
import type { ReadUntil } from './look-parts'
import { dressOf } from './look-picker'
import type { LookFailure } from './look-stage'
import { cardStyles } from './cards'
import { readScene, type SceneInput } from './read-scene'
import { HALF_HOUR_SEC, type FlowScene } from '../../../flow-views/scene'

/** Four scenes a second at most, however fast the turns report. */
const SCENE_EVERY_MS = 250

export interface LookRoomProps extends Pick<SceneInput, 'turns' | 'tasks'> {
  readonly look: LookId
  readonly filters: PictureFilters
  /** Null until they were read once. */
  readonly keepers: SceneInput['keepers'] | null
  /** How the reads behind `keepers`, `turns` and `tasks` went. */
  readonly reads: { readonly keepers: Observed<unknown>; readonly turns: Observed<unknown>; readonly tasks: Observed<unknown> }
  readonly flowRead: FlowRead
  /** Unix seconds when the flows that are shown were read. */
  readonly flowsReadAt: number
  /** The newest ask for the flows, the newest one that was answered, and one more. */
  readonly flowsAsked: number
  readonly flowsAnswered: number
  readonly askFlows: () => void
  readonly transport: PatchbayTransport
  readonly isAdmin: boolean
  readonly canWrite: boolean
  /** Whose each personal Keeper is, as an account id. */
  readonly keeperOwners: ReadonlyMap<string, string>
  readonly onFail: (why: LookFailure) => void
}

/** Asks the tab's one reader of the flows for a read that starts now, and waits for its end. */
function useFlowReread(asked: number, answered: number, read: FlowRead, ask: () => void): () => Promise<boolean> {
  const newest = useRef(asked)
  const waits = useRef<readonly { readonly past: number; readonly done: (ok: boolean) => void }[]>([])
  useEffect(() => {
    newest.current = asked
    const ok = read.kind === 'value' && read.refreshError === null
    for (const wait of waits.current) if (answered > wait.past) wait.done(ok)
    waits.current = waits.current.filter((wait) => answered <= wait.past)
  }, [asked, answered, read])
  return useCallback(() => new Promise((done) => {
    waits.current = [...waits.current, { past: newest.current, done }]
    ask()
  }), [ask])
}

type ReadFacts = Omit<SceneInput, 'laying' | 'tints' | 'nowSec'>
type Known = Pick<SceneInput, 'keepersUntil' | 'turnsUntil' | 'flowsUntil' | 'flowAgesHold' | 'askAgesHold'>

function useScene(facts: ReadFacts, moves: LaneMoves, nowSec: number): ReadonlySignal<FlowScene> {
  const latest = useRef({ ...facts, nowSec })
  latest.current = { ...facts, nowSec }
  const read = (before: FlowScene | null) => {
    const { patches } = latest.current
    if (patches !== null) keptFlowTints.value = tintFlows(keptFlowTints.peek(), patches.patches.map(({ id }) => id))
    return readScene({ ...latest.current, laying: moves.laying.peek(), tints: keptFlowTints.peek() }, before)
  }
  const [first] = useState(() => read(null))
  const scene = useSignal(first)
  const pace = useRef<{ builtAt: number; timer: ReturnType<typeof setTimeout> | null }>({ builtAt: performance.now(), timer: null })
  const halfHour = Math.floor(nowSec / HALF_HOUR_SEC)
  const laying = moves.laying.value

  // The flows come seldom, and a hand that changed one looks for it: they are drawn before their move ends.
  const drawn = useRef({ patches: facts.patches, filters: facts.filters })
  useLayoutEffect(() => {
    if (drawn.current.patches === facts.patches && drawn.current.filters === facts.filters) return
    drawn.current = { patches: facts.patches, filters: facts.filters }
    pace.current.builtAt = performance.now()
    scene.value = read(scene.peek())
  }, [facts.patches, facts.filters])
  useEffect(() => {
    const { current: at } = pace
    if (at.timer !== null) return
    at.timer = setTimeout(() => {
      at.timer = null
      at.builtAt = performance.now()
      scene.value = read(scene.peek())
    }, Math.max(0, at.builtAt + SCENE_EVERY_MS - performance.now()))
  }, [facts.keepers, facts.turns, facts.tasks, facts.patches, facts.asks, facts.diskPct, facts.reader, facts.keepersUntil, facts.turnsUntil, facts.flowsUntil, facts.flowAgesHold, facts.askAgesHold, halfHour])
  useEffect(() => () => { if (pace.current.timer !== null) clearTimeout(pace.current.timer) }, [])
  // A line that was let go stays where the hand left it, so this one does not wait for its turn.
  useLayoutEffect(() => {
    if (facts.filters === undefined && scene.peek().laying !== laying) scene.value = { ...scene.peek(), laying }
  }, [scene, laying, facts.filters])
  return scene
}

/** Up to when an answer holds: null while it follows the server, then the last time it did or was read. */
function useUntil(follows: boolean, nowSec: number, readAt: number): number | null {
  const followed = useRef(0)
  if (follows) followed.current = nowSec
  return follows ? null : Math.max(followed.current, readAt)
}

const readAtOf = (read: Observed<unknown>) => (read.kind === 'value' ? read.updatedAt / 1000 : 0)
const isCurrent = (read: Observed<unknown>) => read.kind === 'value' && read.refreshError === undefined

export function LookRoom(props: LookRoomProps) {
  const { flowRead, flowsReadAt, reads, keepers } = props
  useNowMs1sTicker()
  const nowSec = Math.floor(nowMs1sSignal.value / 1000)
  // Back on the line, each source says for itself whether it was read again.
  const cut = observerStreamLost.value
  const flowsCurrent = flowRead.kind === 'value' && flowRead.refreshError === null
  const cutUntil = useUntil(!cut, nowSec, 0)
  const keepersUntil = useUntil(!cut && isCurrent(reads.keepers), nowSec, readAtOf(reads.keepers))
  const flowsUntil = useUntil(!cut && flowsCurrent, nowSec, flowsReadAt)
  const turn = useKeeperTurnsObservation(reads.turns)
  const heldAt = useTurnHeldAt(turn?.observedAt ?? 0, turn?.stale === false)
  const turnsUntil = heldAt === null ? null : heldAt / 1000
  const tasksUntil = useUntil(!cut && isCurrent(reads.tasks), nowSec, readAtOf(reads.tasks))

  // A refresh advances the scene. Each duration is bounded by the observation of its own source.
  const now = cutUntil === null ? nowSec : Math.max(cutUntil, readAtOf(reads.keepers), turnsUntil ?? 0, flowsReadAt)
  const clock = useSignal(now)
  useLayoutEffect(() => { clock.value = now }, [clock, now])

  const askStatus = hitlSourceStatus.value.asks
  const askRows = pendingAsks.value
  const patches = flowRead.kind === 'value' ? flowRead.snapshot : null
  // The server reads the queues of all Keepers at once, so one of them speaks for all.
  const queue = props.turns === 'live' ? keepers?.map(({ waiting_summary }) => waiting_summary).find(isWaitingUnavailable) : undefined
  const line = lineOf(cutUntil === 0 ? 'unknown' : cutUntil, [
    ...sourceTrouble('Keeper', reads.keepers, keepersUntil),
    // Turns wait for the roster: without it their own trouble is not known yet.
    ...sourceTrouble('턴', reads.turns, null),
    ...flowTrouble(flowRead, flowsUntil),
    ...(askStatus.kind === 'ok' || askStatus.kind === 'unread' ? [] : [{ name: '질문', why: askStatus.message, since: null }]),
    ...sourceTrouble('작업', reads.tasks, tasksUntil),
    ...answerTroubles(patches, queue === undefined ? null : queue.reason ?? ''),
  ], nowSec)

  // The list and the drawings share turnViewOf. A missing stream freezes elapsed
  // time, but a roster or flow refresh cannot change the state of a turn.
  const asksRead = askStatus.kind === 'ok' || askRows.length > 0
  const asks = useMemo(
    () => (asksRead ? askRows.map(({ prompt, ...ask }) => ({ ...ask, promptSummary: prompt })) : null),
    [asksRead, askRows],
  )
  const known: Known = {
    keepersUntil, turnsUntil, flowsUntil,
    askAgesHold: !cut && askStatus.kind === 'ok',
    flowAgesHold: flowsCurrent && (flowsUntil === null || now <= flowsUntil),
  }
  return html`
    ${line !== null && html`<p className="lk-line" role="status" data-testid="lanes-look-line" title=${line.title || undefined}>${line.text}</p>`}
    ${keepers === null
      // A look counts the Keepers it is given. Before they are read it would say that there are none.
      ? html`<div className="lk-frame" style=${dressOf(LOOKS[props.look], props.look)}></div>`
      : html`<${OpenRoom} ...${props} keepers=${keepers} asks=${asks} clock=${clock} nowSec=${nowSec} known=${known} />`}
  `
}

function OpenRoom(props: LookRoomProps & Pick<SceneInput, 'keepers' | 'asks' | 'nowSec'> & {
  readonly clock: ReadonlySignal<number>
  readonly known: Known
}) {
  const { flowRead, transport, asks, clock, keepers, turns, tasks } = props
  const look = useMemo(() => ({ ...LOOKS[props.look], id: props.look, loadCards: cardStyles[props.look] }), [props.look])
  const patches = flowRead.kind === 'value' ? flowRead.snapshot : null
  const { isAdmin, canWrite, keeperOwners } = props
  const reread = useFlowReread(props.flowsAsked, props.flowsAnswered, flowRead, props.askFlows)
  const moves = useMemo(() => laneMovesFor(transport), [transport])
  const names = useKeeperNames(keepers)
  useLayoutEffect(
    () => moves.know({ patches, isAdmin, canWrite, keeperOwners, keepers: new Set(names) }),
    [moves, patches, isAdmin, canWrite, keeperOwners, names],
  )
  useLayoutEffect(() => moves.join(reread), [moves, reread])

  const diskPct = hostDiskReading.value?.filesystem?.capacityPercent ?? null
  const session = authSession.value
  const reader = session.kind === 'signed_in' ? session.accountId : null
  const candles = useCandles(keepers)
  const { keepersUntil, flowsUntil } = props.known
  const until = useMemo<ReadUntil>(() => ({ keepers: keepersUntil, flows: flowsUntil }), [keepersUntil, flowsUntil])
  const { filters } = props.filters.state.value
  const filtered = filterCount(filters) > 0
  const workingUnknown = filters.working && (turns === 'unseen' || keepers.some(k => k.turn_unread))
  const scene = useScene({ keepers, turns, tasks, patches, asks, diskPct, reader,
    filters: filtered ? filters : undefined, ...props.known }, moves, props.nowSec)

  // A drag or an unplug on a partial line could edit cables the reader cannot see.
  return html`
    <${LookFrame} look=${look} scene=${scene} clock=${clock} candles=${candles} moves=${moves}
      filters=${props.filters} workingUnknown=${workingUnknown} canWrite=${canWrite && !filtered} until=${until} onFail=${props.onFail} />
  `
}
