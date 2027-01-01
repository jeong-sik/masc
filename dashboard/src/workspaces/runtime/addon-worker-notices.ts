import { useCallback, useEffect, useState } from 'react'
import { html } from '../../lib/html'
import type { LaneAddonInstanceRow } from './types'

type Operation = 'detach' | 'restart' | 'observe'
type Notice = {
  readonly key: string
  readonly epoch: number
  readonly operation: Operation
  readonly instanceId: string
  readonly text: string
}

/** Parallel operations can finish in either order, including after the selected worker changes. */
export function useWorkerNotices(epoch: number, admin: boolean, writable: boolean) {
  const [notices, setNotices] = useState<readonly Notice[]>([])
  const visible = useCallback((notice: Notice) =>
    notice.epoch === epoch && (notice.operation === 'observe' ? writable : admin), [epoch, admin, writable])
  useEffect(() => {
    setNotices(current => current.every(visible) ? current : current.filter(visible))
  }, [visible])

  function report(worker: LaneAddonInstanceRow, operation: Operation, text: string | null) {
    const instanceId = worker.instance_id
    const key = JSON.stringify([epoch, instanceId, worker.incarnation, operation])
    setNotices(current => {
      const others = current.filter(notice => notice.key !== key)
      return text === null ? others : [...others, { key, epoch, operation, instanceId, text }]
    })
  }

  const messages = notices.filter(visible).map(notice => html`
    <div key=${notice.key} className="ap-error wka-h" style=${{ flexShrink: 0 }}>
      <span role="alert">${notice.instanceId} ${notice.text}</span>
      <button type="button" className="btn-ghost" aria-label=${`${notice.instanceId} 안내 닫기`}
        onClick=${() => setNotices(current => current.filter(item => item !== notice))}>닫기</button>
    </div>
  `)
  return { report, messages }
}
