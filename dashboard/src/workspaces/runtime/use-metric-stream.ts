import { resourceCache } from '../../core/resource-cache'
import { useEffect, useMemo, useState } from 'react'
import { acquireViewStream } from '../../core/view-stream-slot'
import { isJsonRecord } from '../../lib/wire-decode'
import { openViewSseStream } from './types'

interface Stream<T> {
  readonly view: string
  readonly epoch: number
  readonly instance: string | null
  readonly path: string
  readonly decode: (payload: unknown) => T | null
  readonly cacheKey: string
  readonly observedAt?: (value: T) => number
}

interface Reading<T> {
  readonly owner: Stream<T>
  readonly value: T | null
  readonly error: string | null
  readonly live: boolean
}

/** A successful handshake only grants a connection. A live reading requires
 * an accepted frame from this session, Observer instance and request. */
export function useMetricStream<T>(
  { view, epoch, instance, path, decode, cacheKey, observedAt }: Stream<T>,
) {
  const owner = useMemo(() => ({ view, epoch, instance, path, decode, cacheKey, observedAt }),
    [view, epoch, instance, path, decode, cacheKey, observedAt])
  const [reading, setReading] = useState<Reading<T> | null>(null)

  useEffect(() => {
    if (!owner.instance) return
    const handle = acquireViewStream(owner.view, signal => {
      const clear = () => setReading(prior => prior?.owner === owner ? null : prior)
      const fail = (error: string) => setReading({ owner, error, value: null, live: false })
      const receive = (data: unknown) => {
        if (isJsonRecord(data) && typeof data.error === 'string' && data.error.trim()) {
          fail(data.error.trim())
          return
        }
        try {
          const value = owner.decode(data)
          if (value === null) {
            fail('요청한 기간과 집계를 확인할 수 없습니다.')
            return
          }
          if (!resourceCache.acceptFrame(owner.cacheKey, owner.epoch, value, owner.observedAt)) return
          setReading({ owner, value, error: null, live: true })
        } catch (error) {
          fail(error instanceof Error ? error.message : String(error))
        }
      }
      openViewSseStream(owner.path, signal,
        frame => { if (!signal.aborted) receive(frame.data) },
        (status, detail) => {
          if (signal.aborted || status === 'open') return
          if (status === 'error') {
            if (typeof detail === 'object') {
              resourceCache.rejectFrame(owner.cacheKey, owner.epoch, detail)
              fail(detail.message)
            } else fail(detail || '실시간 연결을 확인할 수 없습니다.')
            return
          }
          // The cache retains the accepted frame on EOF. Only mark the
          // network delivery as closed. A later HTTP result can replace it.
          setReading(prior => prior?.owner === owner && prior.live ? null : prior)
        },
      )
      return clear
    })
    return () => handle.release()
  }, [owner])

  return reading?.owner === owner ? reading : null
}
