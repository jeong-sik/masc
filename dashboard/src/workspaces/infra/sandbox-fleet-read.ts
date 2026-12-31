/**
 * `Query.sandboxes` and `Query.keeperCleanup`, which the Sandboxes and the Disk screens both draw from: one read, so the
 * two never disagree. The server measures the disk on every read and the sandboxes in the background.
 */

import { useCallback, useEffect } from 'react'
import { fetchSandboxFleet } from '../../api/sandboxes-relay'
import { DEFAULT_GET_TIMEOUT_MS } from '../../config/constants'
import { authSession, canAccessAdmin, formatObserved, resourceCache, sessionEpoch } from '../../core'
import { extractObserverTopics, subscribeObserverFrames, subscribeObserverReconnect, subscribeObserverResync } from '../../core/observer'
import type { Observed } from '../../core/resource-cache'
import { html } from '../../lib/html'
import type { SandboxFleet, SandboxFleetRead } from './sandboxes-model'

export const SANDBOXES_KEY = 'infra:sandboxes'
const SANDBOXES_TTL_MS = 15_000
export const MEASURE_AGAIN = '전체 다시 재기'
export const READ_DISK = '다시 재기'

export function loadSandboxFleet(reason: 'mount' | 'manual'): Promise<unknown> {
  if (!canAccessAdmin(authSession.peek())) return Promise.resolve()
  return resourceCache.fetch<SandboxFleetRead>(
    SANDBOXES_KEY,
    (signal) => fetchSandboxFleet({ signal, timeoutMs: DEFAULT_GET_TIMEOUT_MS }),
    { ttlMs: SANDBOXES_TTL_MS, topics: ['infra_sandboxes', 'sandboxes', 'host_disk'], reason },
  )
}

export interface FleetReading {
  /** Null for a session that may not read it, and until it has been read. */
  readonly fleet: SandboxFleet | null
  readonly mayRead: boolean
  readonly read: Observed<SandboxFleetRead>
  readonly again: () => Promise<unknown>
  /** Reads what was changed from here. Unlike `again` it waits for a read that is out and does not cancel it, so that
   *  each of several changes in a row ends with a read of its own. */
  readonly afterChange: () => Promise<unknown>
}

function readAfterChange(): Promise<unknown> {
  resourceCache.invalidateKey(SANDBOXES_KEY)
  return loadSandboxFleet('mount')
}

export function useSandboxFleet(): FleetReading {
  const epoch = sessionEpoch.value
  const mayRead = canAccessAdmin(authSession.value)
  const read = resourceCache.observe<SandboxFleetRead>(SANDBOXES_KEY).value

  useEffect(() => {
    if (!mayRead) return
    void loadSandboxFleet('mount')
    // `host_disk` says the disk changed between sandbox probes, or that a
    // cleanup pass or step ended. The sandbox read measures the disk again
    // and carries the cleanup results, so it shows both after the notice.
    const frames = subscribeObserverFrames((frame) => {
      const topics = extractObserverTopics(frame)
      if (topics.includes('infra_sandboxes') || topics.includes('host_disk')) void loadSandboxFleet('mount')
    })
    const refresh = () => { void loadSandboxFleet('manual') }
    const reconnect = subscribeObserverReconnect(refresh)
    const resync = subscribeObserverResync(refresh)
    return () => { frames(); reconnect(); resync() }
  }, [epoch, mayRead])

  const again = useCallback(() => loadSandboxFleet('manual'), [])
  const data = mayRead && read.kind === 'value' ? read.data : null
  return { fleet: data !== null && !('observation' in data) ? data : null, mayRead, read, again, afterChange: readAfterChange }
}

/** What stands in place of the screen while there is nothing to draw from. */
export function FleetReadState({ reading, measureLabel }: { readonly reading: FleetReading; readonly measureLabel: string }) {
  const { read, mayRead } = reading
  if (!mayRead) return html`<div className="wka-card dtable-absent" data-testid="sandboxes-admin-locked" role="status">관리자만 볼 수 있습니다.</div>`
  switch (read.kind) {
    case 'loading':
      return html`<div className="wka-card dtable-absent" role="status">불러오는 중…</div>`
    case 'failed':
      return html`
        <div className="ap-error" role="alert">
          ${read.error.kind === 'forbidden'
            ? '관리자만 볼 수 있습니다 (HTTP 403).'
            : read.error.kind === 'timeout'
              ? `응답 시간이 초과됐습니다. 「${measureLabel}」를 눌러 다시 시도하세요.`
              : `읽지 못했습니다: ${read.error.message}`}
        </div>
      `
    case 'absent':
    case 'unreported':
      return html`<div className="wka-card dtable-absent" data-testid="sandboxes-empty-status" role="status">${formatObserved(read)}</div>`
    case 'value':
      return 'observation' in read.data
        ? html`<div className="wka-card dtable-absent" data-testid="sandboxes-first-measure" role="status">서버가 처음 재는 중입니다.</div>`
        : null
  }
}
