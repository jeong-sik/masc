/** The design board of one installation: people compare drafts there and choose. */

import { signal, type Signal } from '@preact/signals-react'
import { Suspense, useEffect, useState, type KeyboardEvent } from 'react'
import './design-board.css'
import { ErrorBoundary } from '../../components/common/error-boundary'
import { authSession, currentSessionEpoch, sessionEpoch } from '../../core/auth'
import { subscribeObserverFrames, subscribeObserverReconnect, subscribeObserverResync } from '../../core/observer'
import { followReads } from '../../core/observer-notice'
import { resourceCache, type Observed } from '../../core/resource-cache'
import type { ApiError } from '../../core/transport'
import { html } from '../../lib/html'
import { preventRepeatedEnter } from '../../lib/keyboard'
import { createPreloadableLazy } from '../../lib/lazy-component'
import { isRecord } from '../../lib/type-guards'
import { entityPath, ROUTE } from '../../routes/paths'
import type { ResolvedRoute } from '../../routes/router'
import { readLaneAddons } from '../runtime/addon-address'
import { askOperator } from '../runtime/addon-operator'
import { LANE_ADDONS_CACHE_KEY, type LaneAddonsPayload } from '../runtime/types'
import { DESIGN_STUDIO } from './design-ask'
import { openHands, type Hands } from './design-by-hand'
import { DesignChoose } from './design-choose'
import { DesignDraft } from './design-draft'
import { openElements, type Elements } from './design-elements'
import { DesignGather } from './design-gather'
import { openCounter, type Counter } from './design-hand-in'
import { openLine, type Line } from './design-line'
import { openMail, type Mail } from './design-mail'
import { openShelf, type Shelf } from './design-pictures'
import { openPins, type Pins } from './design-pins'
import { DesignProject } from './design-project'
import { openStore, type DesignStore } from './design-store'
import { DesignStory } from './design-story'
import { designStudioAt, isTakenAway } from './design-studio'
import { DesignAsked, DesignWaiting } from './design-waiting'

/** What the screens of one board share. */
export interface Board {
  readonly installationId: string
  /** Names what this browser keeps for one person until it is handed in: one account, in one workspace, on this board. */
  readonly marksScope: string
  /** The way to the worker. */
  readonly line: Line
  readonly store: DesignStore
  readonly shelf: Shelf
  readonly elements: Elements
  readonly hands: Hands
  readonly counter: Counter
  readonly mail: Mail
  readonly pins: Pins
  /** Reads the studio again, and fetches the pictures that failed once more. */
  refresh(): void
}

/** Whom the calls of a board have met. `worker` stays: one that is gone may only be starting again. */
type Met = 'nothing_yet' | 'nobody' | 'worker'

interface OpenBoard extends Board {
  readonly epoch: number
  readonly met: Signal<Met>
  /** `closed` once its installation was taken away. */
  use: 'new' | 'asked' | 'closed'
  /** The worker that the list of plugins named last. */
  instance?: string
}

let opened: OpenBoard | null = null

/**
 * The board stays open while the page is: its pictures are fetched and decoded once. It calls the installation, whichever
 * worker it has. The list of plugins names that worker, but it is long and comes later than the worker's own answer.
 */
function boardOf(epoch: number, installationId: string): OpenBoard {
  if (opened !== null && opened.epoch === epoch && opened.installationId === installationId) return opened
  opened?.shelf.close()
  const met = signal<Met>('nothing_yet')
  const line = openLine(async (action) => {
    if (board.use === 'closed') return null
    board.use = 'asked'
    const answer = await askOperator(epoch, { installation_id: installationId, addon_id: DESIGN_STUDIO },
      { mode: 'invoke', arguments: { action } })
    if (answer === null) return null
    if (answer.ok) met.value = 'worker'
    else if (answer.error.kind === 'conflict_cas') {
      // Nobody runs there, or the worker went down over this call. The list says what became of it. It is long, so one that
      // is on its way is not begun anew: what changes after it has a notice of its own.
      if (met.peek() === 'nothing_yet') met.value = 'nobody'
      void readLaneAddons(resourceCache.isFetching(LANE_ADDONS_CACHE_KEY) ? 'mount' : 'manual')
    }
    return answer
  })
  const store = openStore(line)
  const shelf = openShelf(line)
  const elements = openElements(line)
  const session = authSession.peek()
  const marksScope = JSON.stringify(session.kind === 'signed_in'
    ? [session.workspaceId, session.accountId, installationId]
    : [epoch, installationId])
  const available = () => board.use !== 'closed' && epoch === currentSessionEpoch()
  const counter = openCounter(installationId, marksScope, store, available, {
    async unsent(design, left) {
      await board.pins.still(design.design)
      return await mail.unsent(design, left)
    },
    settle: (design, left) => board.pins.settle(design, left),
  })
  const mail: Mail = openMail(store, counter, available)
  const board: OpenBoard = {
    epoch, installationId, marksScope, met, use: 'new', line, store, shelf, elements, counter, mail,
    hands: openHands({ line, shelf, elements, store }),
    pins: openPins(marksScope, line, store, mail.tell),
    refresh() { store.refresh(); shelf.retry() },
  }
  opened = board
  return board
}

type Worker =
  | { readonly kind: 'running'; readonly instance: string }
  /** The list of plugins is being read, or says that the worker is starting. */
  | { readonly kind: 'looking' }
  /** `gone` says that the installation is switched off, or no more. Otherwise its worker may come back. */
  | { readonly kind: 'none'; readonly say: string; readonly gone: boolean }

/** What the list says of an installation that has no running worker. */
function stoppedIn(addons: LaneAddonsPayload, installationId: string): Worker {
  const gone = isTakenAway(addons, installationId)
  const application = addons.configuration?.declarations.find(({ id, enabled }) => id === installationId && enabled)?.application
  switch (application?.kind) {
    case 'starting': return { kind: 'looking' }
    case 'failed': return { kind: 'none', say: `디자인 스튜디오를 켜지 못했습니다. ${application.messages.join(' ')}`, gone }
    case 'unknown':
      return { kind: 'none', say: `디자인 스튜디오가 켜져 있는지 확인하지 못했습니다. ${application.messages.join(' ')}`, gone }
    case 'applied':
    case 'cleaning':
    case 'inactive':
    case undefined: return { kind: 'none', say: '디자인 스튜디오가 켜져 있지 않습니다.', gone }
  }
}

const unreadBecause = ({ message }: ApiError): Worker =>
  ({ kind: 'none', say: `플러그인 목록을 읽지 못했습니다. ${message}`, gone: false })

function workerOf(addons: Observed<LaneAddonsPayload>, installationId: string): Worker {
  switch (addons.kind) {
    case 'loading': return { kind: 'looking' }
    case 'value': {
      const running = designStudioAt(addons.data, installationId)
      if (running !== undefined) return { kind: 'running', instance: running.instance_id }
      if (addons.refreshError !== undefined) return unreadBecause(addons.refreshError)
      return addons.stale ? { kind: 'looking' } : stoppedIn(addons.data, installationId)
    }
    case 'failed': return unreadBecause(addons.error)
    case 'absent':
    case 'unreported': return { kind: 'none', say: addons.reason ?? '서버가 플러그인 목록을 알려 주지 않았습니다.', gone: false }
  }
}

const numberIn = (text: string | undefined) => (text !== undefined && /^[1-9]\d{0,8}$/.test(text) ? Number(text) : undefined)

const guide = createPreloadableLazy(async () => (await import('./design-guide')).DesignGuide)

function DesignScreen({ board, query }: { board: Board; query: ResolvedRoute['query'] }) {
  const { ask, design } = query
  const project = query.project || undefined
  if (query.guide !== undefined) return html`
    <${ErrorBoundary} label="디자인 스튜디오 설명서" severity="recoverable">
      <${Suspense} fallback=${html`<div className="db-alone"><p role="status">설명서를 여는 중입니다.</p></div>`}>
        <${guide.Component} installationId=${board.installationId} />
      <//>
    <//>`
  if (ask !== undefined) return html`<${DesignAsked} key=${ask} board=${board} ask=${ask} />`
  if (design === undefined) {
    if (query.gather !== undefined) return html`<${DesignGather} key=${project ?? ''} board=${board} project=${project} />`
    if (project !== undefined) return html`<${DesignProject} key=${project} board=${board} project=${project} />`
    return html`<${DesignWaiting} board=${board} />`
  }
  const round = numberIn(query.round)
  if (round !== undefined) return html`<${DesignChoose} key=${`${design}:${round}`} board=${board} design=${design} round=${round} />`
  return html`<${Reading} key=${design} board=${board} design=${design} query=${query} />`
}

// Keep only the history the reader came from. A direct draft link never
// builds a hidden list. Leaving this design drops its cards altogether.
function Reading({ board, design, query }: { board: Board; design: string; query: ResolvedRoute['query'] }) {
  const draft = numberIn(query.draft)
  const shown = draft === undefined
  const [visited, remember] = useState(shown)
  useEffect(() => { if (shown) remember(true) }, [shown])
  const initialCompare = numberIn(query.compare)
  const initialFrame = query.frame || undefined
  return html`
    ${(shown || visited) && html`<${DesignStory} board=${board} design=${design} shown=${shown} />`}
    ${draft !== undefined && html`<${DesignDraft}
      key=${`${design}/${draft}/${initialCompare ?? ''}/${initialFrame ?? ''}`}
      board=${board} design=${design} draft=${draft}
      initialCompare=${initialCompare} initialFrame=${initialFrame}
    />`}
  `
}

export interface DesignBoardProps {
  readonly route: ResolvedRoute
  readonly installationId: string
}

// Focus can move to a different button while Enter is still down. Guard
// activation once for the board, leaving editors and native selects alone.
function buttonKey(event: KeyboardEvent) {
  if (event.target instanceof HTMLButtonElement) preventRepeatedEnter(event)
}

export function DesignBoard({ route, installationId }: DesignBoardProps) {
  const epoch = sessionEpoch.value
  const addons = resourceCache.observeKeepingLastValue<LaneAddonsPayload>(LANE_ADDONS_CACHE_KEY).value
  const worker = workerOf(addons, installationId)
  const instance = worker.kind === 'running' ? worker.instance : undefined
  const board = boardOf(epoch, installationId)
  const met = board.met.value
  // Nothing more is read there, nothing of it stays on display, and a studio installed later begins with a board of its own.
  if (worker.kind === 'none' && worker.gone && board.use === 'asked') {
    board.use = 'closed'
    board.shelf.close()
    opened = null
  }

  // Every plugin that writes something down puts the list out of date, and it is long. So while it names the worker it is
  // read again only when a worker began or ended. Without one, any change may be the one that this board waits for. A list
  // that could not be read is read again when the stream of changes is back.
  const outdated = addons.kind === 'loading'
    || (addons.kind === 'value' && addons.stale && addons.refreshError === undefined && instance === undefined)
  useEffect(() => { if (outdated) void readLaneAddons('mount') }, [outdated, addons])
  useEffect(() => {
    // Nobody told this board what began or ended while it was not open.
    void readLaneAddons('mount')
    return followReads(['lane_addon_workers'], () => { void readLaneAddons('mount') })
  }, [epoch])

  // The studio is read again when it says that something changed, when another worker took over, and when a notice may have
  // been missed.
  useEffect(() => {
    // Whoever comes back to the board gets another try at the pictures that failed.
    board.shelf.retry()
    const stops = [
      // A word that brings the worker down would do so again at every notice. So words go once more only when this
      // browser was away.
      subscribeObserverReconnect(() => { board.refresh(); board.pins.sendAll() }),
      subscribeObserverResync(board.refresh),
    ]
    return () => stops.forEach(stop => stop())
  }, [board])
  // A list that could not be read again may name a worker that is gone.
  const isNamed = addons.kind === 'value' && addons.refreshError === undefined
  useEffect(() => {
    if (instance !== undefined) {
      if (board.instance !== undefined && board.instance !== instance) board.refresh()
      board.instance = instance
    }
    // While the list was read again, only the worker that it had named was heard.
    if (!isNamed && board.instance !== undefined) board.refresh()
    const known = isNamed ? board.instance : undefined
    return subscribeObserverFrames(({ data }) => {
      // Until the list has named the worker, any of them may be it.
      if (isRecord(data) && data.dataset === 'lane_addons' && (known === undefined || data.instance_id === known)) board.refresh()
    })
  }, [board, instance, isNamed])

  // The first question goes out before the list is here: its answer, too, says that a worker runs. A worker that is only
  // starting again keeps the board on display.
  const ready = board.use !== 'closed' && epoch === currentSessionEpoch()
    && (met === 'worker' || instance !== undefined || (addons.kind !== 'value' && met === 'nothing_yet'))
  // A letter pressed in the room must not decide the approval that the shell shows above it (fast-approval-strip.ts).
  // WebKit can focus the nearest focusable ancestor of a clicked button.
  // Keep that fallback in the board without adding a Tab stop.
  return html`
    <section className="db-room" data-answering tabIndex=${-1} onKeyDownCapture=${buttonKey}>
      ${ready
        ? html`<${DesignScreen} key=${board.marksScope} board=${board} query=${route.query} />`
        : html`
          <div className="db-alone">
            ${worker.kind === 'none'
              ? html`<p role="alert">${worker.say}</p><a className="db-key" href=${`#${entityPath(ROUTE.lanesAddons, installationId)}`}>플러그인 보기</a>`
              : html`<p role="status">디자인 스튜디오를 찾고 있습니다.</p>`}
          </div>`}
    </section>`
}
