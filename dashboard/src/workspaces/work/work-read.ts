import { useEffect, useEffectEvent } from 'react'
import { InlineSpinner } from '../../components/common/inline-spinner'
import { WORK_READ_COALESCE_MS } from '../../config/constants'
import { authSession, canAccessMemberWorkspace, isEpochCurrent, sessionEpoch } from '../../core/auth'
import {
  extractObserverTopics, subscribeObserverFrames, subscribeObserverReconnect, subscribeObserverResync,
} from '../../core/observer'
import type { Observed } from '../../core/resource-cache'
import { html } from '../../lib/html'

/** A tab refreshes its own reads on a matching event or stream recovery.
 * A change in selection while events coalesce must read the current item. */
export function useWorkRefresh(topics: readonly string[], refresh: () => void) {
  const epoch = sessionEpoch.value
  const read = useEffectEvent(refresh)
  useEffect(() => {
    let timer: ReturnType<typeof setTimeout> | null = null
    const request = () => {
      if (timer !== null) return
      timer = setTimeout(() => {
        timer = null
        if (isEpochCurrent(epoch) && canAccessMemberWorkspace(authSession.peek())) read()
      }, WORK_READ_COALESCE_MS)
    }
    const unsubscribe = subscribeObserverFrames(frame => {
      if (extractObserverTopics(frame).some(topic => topics.includes(topic))) request()
    })
    const resync = subscribeObserverResync(reason => {
      if (isEpochCurrent(epoch) && reason === 'observer_resync_required') request()
    })
    const reconnect = subscribeObserverReconnect(request)
    return () => {
      unsubscribe()
      resync()
      reconnect()
      if (timer !== null) clearTimeout(timer)
    }
  }, [epoch, topics])
}

export function sourceAlert(label: string, observation: Observed<unknown>) {
  switch (observation.kind) {
    case 'loading':
    case 'value':
      return null
    case 'absent':
    case 'unreported':
    case 'failed': {
      const reason = observation.kind === 'failed' ? observation.error.message : observation.reason
      return html`
        <div className="wk-notice wk-notice--warn wk-inset" role="alert">
          ${label} 조회 불가${reason ? ` · ${reason}` : ''}
        </div>
      `
    }
  }
}

/** Each source's `late` is `useLateRead` of its observation. A retained
 *  result is an earlier read whatever the cache says, so it is said at once. */
export function renderWorkSyncPill(sources: readonly { label: string; observation: Observed<unknown>; late: boolean; retained?: boolean }[]) {
  const loadingLabels: string[] = []
  const staleLabels: string[] = []
  for (const s of sources) {
    if (s.observation.kind === 'loading') {
      loadingLabels.push(s.label)
    } else if (s.observation.kind === 'value' && (s.late || Boolean(s.retained))) {
      staleLabels.push(s.label)
    }
  }
  const parts: string[] = []
  if (loadingLabels.length > 0) parts.push(`${loadingLabels.join(', ')} 불러오는 중…`)
  if (staleLabels.length > 0) parts.push(`${staleLabels.join(', ')} · 마지막 조회 결과`)
  if (parts.length === 0) return null
  const text = parts.join(' · ')
  const tone = staleLabels.length > 0 ? 'warn' : 'info'
  return html`
    <span className=${`wk-status-pill wk-status-pill--${tone}`} role="status" title=${text}>
      ${loadingLabels.length > 0 && html`<${InlineSpinner} />`}
      <span className="wk-status-pill-text">${text}</span>
    </span>
  `
}
