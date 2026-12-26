/** The design board of one installation: what its Keepers draw, and what they ask a person about it. */

import { useEffect } from 'react'
import './design-board.css'
import { currentSessionEpoch, sessionEpoch } from '../../core/auth'
import { subscribeObserverFrames, subscribeObserverReconnect, subscribeObserverResync } from '../../core/observer'
import { resourceCache, type Observed } from '../../core/resource-cache'
import { html } from '../../lib/html'
import { isRecord } from '../../lib/type-guards'
import { entityPath, ROUTE } from '../../routes/paths'
import type { ResolvedRoute } from '../../routes/router'
import { readLaneAddons } from '../runtime/addon-address'
import { readOperator, type OperatorAddress } from '../runtime/addon-operator'
import { LANE_ADDONS_CACHE_KEY, type LaneAddonsPayload } from '../runtime/types'
import { openLine } from './design-line'
import { openStore, type DesignStore } from './design-store'
import { designStudioAt } from './design-studio'
import { DesignWaiting } from './design-waiting'

/** What the screens of one board share. */
export interface Board {
  readonly installationId: string
  readonly store: DesignStore
}

interface OpenBoard extends Board {
  readonly epoch: number
  /** The running worker. A restarted one has another incarnation; what was read stays. */
  address: OperatorAddress | null
}

let opened: OpenBoard | null = null

/** The board stays open while the page is: a person who comes back finds what was there. */
function boardOf(epoch: number, installationId: string): OpenBoard {
  if (opened !== null && opened.epoch === epoch && opened.installationId === installationId) return opened
  const line = openLine(async (action) => {
    if (board.address === null) return null
    const answer = await readOperator(epoch, board.address, { mode: 'invoke', arguments: { action } })
    // Another worker runs by now. The list says which.
    if (answer !== null && !answer.ok && answer.error.kind === 'conflict_cas') void readLaneAddons('manual')
    return answer
  })
  const board: OpenBoard = { epoch, installationId, address: null, store: openStore(line) }
  opened = board
  return board
}

type Worker =
  | { readonly kind: 'running'; readonly address: OperatorAddress }
  | { readonly kind: 'looking' }
  | { readonly kind: 'none' | 'removed'; readonly say: string }

function workerOf(addons: Observed<LaneAddonsPayload>, installationId: string): Worker {
  switch (addons.kind) {
    case 'loading': return { kind: 'looking' }
    case 'value': {
      const running = designStudioAt(addons.data, installationId)
      if (running !== undefined) {
        return { kind: 'running', address: { instance_id: running.instance_id, expected_incarnation: running.incarnation } }
      }
      if (addons.stale) return { kind: 'looking' }
      const configuration = addons.data.configuration
      const declaration = configuration?.declarations.find(one => one.id === installationId)
      if (declaration?.enabled) {
        const application = declaration.application
        if (application.kind === 'failed' || application.kind === 'unknown') {
          return { kind: 'none', say: application.messages.join(' ') || '디자인 스튜디오를 시작하지 못했습니다.' }
        }
        return { kind: 'looking' }
      }
      return {
        kind: configuration?.complete ? 'removed' : 'none',
        say: '디자인 스튜디오가 켜져 있지 않습니다.',
      }
    }
    case 'failed': return { kind: 'none', say: `플러그인 목록을 읽지 못했습니다. ${addons.error.message}` }
    case 'absent':
    case 'unreported': return { kind: 'none', say: addons.reason ?? '서버가 플러그인 목록을 알려 주지 않았습니다.' }
  }
}

export interface DesignBoardProps {
  readonly route: ResolvedRoute
  readonly installationId: string
}

export function DesignBoard({ installationId }: DesignBoardProps) {
  const epoch = sessionEpoch.value
  const addons = resourceCache.observe<LaneAddonsPayload>(LANE_ADDONS_CACHE_KEY).value
  const worker = workerOf(addons, installationId)
  const address = worker.kind === 'running' ? worker.address : null
  const instance = address?.instance_id
  const incarnation = address?.expected_incarnation
  const board = boardOf(epoch, installationId)
  if (address !== null) board.address = address
  else if (worker.kind === 'removed' && board.address !== null) {
    board.address = null
    opened = null
  }

  const needsList = worker.kind === 'looking' || (addons.kind === 'value' && addons.stale)
  useEffect(() => { if (needsList) void readLaneAddons('mount') }, [epoch, needsList, addons])

  // The studio is read again when it says that something changed, and when a notice of that may have been missed.
  useEffect(() => {
    if (instance === undefined) return
    const refresh = () => board.store.refresh()
    refresh()
    const stops = [
      subscribeObserverFrames(({ data }) => {
        if (isRecord(data) && data.dataset === 'lane_addons' && data.instance_id === instance) refresh()
      }),
      subscribeObserverReconnect(refresh),
      subscribeObserverResync(refresh),
    ]
    return () => stops.forEach(stop => stop())
  }, [board, instance, incarnation])

  // A worker that is only starting again keeps the board on display.
  const ready = board.address !== null && epoch === currentSessionEpoch()
  return html`
    <section className="db-room">
      ${ready
        ? html`<${DesignWaiting} board=${board} />`
        : html`
          <div className="db-alone">
            ${worker.kind === 'none' || worker.kind === 'removed'
              ? html`<p role="alert">${worker.say}</p><a className="db-key" href=${`#${entityPath(ROUTE.lanesAddons, installationId)}`}>플러그인 보기</a>`
              : html`<p role="status">디자인 스튜디오를 찾고 있습니다.</p>`}
          </div>`}
    </section>`
}
