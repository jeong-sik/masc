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
  readonly accept?: (epoch: number, value: T) => boolean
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
  { view, epoch, instance, path, decode, accept }: Stream<T>,
) {
  const owner = useMemo(() => ({ view, epoch, instance, path, decode, accept }),
    [view, epoch, instance, path, decode, accept])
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
          if (owner.accept && !owner.accept(owner.epoch, value)) return
          setReading({ owner, value, error: null, live: true })
        } catch (error) {
          fail(error instanceof Error ? error.message : String(error))
        }
      }
      openViewSseStream(owner.path, signal,
        frame => { if (!signal.aborted) receive(frame.data) },
        (status, detail) => {
          if (signal.aborted || status === 'open') return
          if (status === 'error') fail(detail || '실시간 연결을 확인할 수 없습니다.')
          // A server may finish after sending a usable, partial observation.
          // The last accepted answer is still a snapshot, including zero.
          else setReading(prior => prior?.owner === owner && prior.live ? { ...prior, live: false } : prior)
        },
      )
      return clear
    })
    return () => handle.release()
  }, [owner])

  return reading?.owner === owner ? reading : null
}
