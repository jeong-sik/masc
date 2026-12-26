import { html } from '../../lib/html'
import { useCallback, useEffect, useState } from 'react'
import { InlineSpinner } from '../../components/common/inline-spinner'
import type { ApiError } from '../../core/transport'
import { createManagedAsyncResource } from '../../lib/async-state'
import type { Result } from '../../lib/result'

type KeeperReadResult<T> =
  | { readonly kind: 'received'; readonly data: T | null }
  | { readonly kind: 'failed'; readonly error: ApiError; readonly data: T | null }

export function useKeeperRead<T>(
  fetcher: (signal: AbortSignal) => Promise<Result<T, ApiError>>,
  missingIsAbsent = false,
  enabled = true,
  { retainOnError = true }: { retainOnError?: boolean } = {},
) {
  const [resource] = useState(() => createManagedAsyncResource<KeeperReadResult<T>>())
  const refresh = useCallback(() => {
    if (!enabled) return Promise.resolve(undefined)
    return resource.load(async (signal, previous) => {
      const result = await fetcher(signal)
      if (result.ok) return { kind: 'received', data: result.value }
      if (missingIsAbsent && result.error.kind === 'not_found') return { kind: 'received', data: null }
      const clear = !retainOnError || result.error.kind === 'unauthorized' || result.error.kind === 'forbidden'
      return { kind: 'failed', error: result.error, data: clear ? null : previous?.data ?? null }
    })
  }, [resource, fetcher, missingIsAbsent, enabled, retainOnError])

  useEffect(() => {
    if (!enabled) {
      resource.cancel()
      return undefined
    }
    void refresh()
    return () => resource.cancel()
  }, [resource, refresh, enabled])

  const { data: result, loading, error } = resource.state.value
  const lastData = enabled ? result?.data ?? null : null
  const failure = enabled
    ? (error ?? (result?.kind === 'failed' && !loading ? result.error.message : null))
    : null
  return {
    data: lastData,
    received: enabled && !loading && failure === null && result?.kind === 'received',
    loading: enabled && loading,
    error: failure,
    refresh,
    accept: (data: T) => resource.reset({ kind: 'received', data }),
  }
}

export function KeeperReadNotice({ label, read }: {
  readonly label: string
  readonly read: { readonly data: unknown; readonly received: boolean; readonly loading: boolean
    readonly error: string | null; readonly refresh: () => Promise<unknown> }
}) {
  const previous = read.data !== null
  if (read.loading) {
    if (previous) {
      return html`
        <div className="kp-pill" data-tone="info" role="status" style=${{ alignSelf: 'flex-start' }}>
          <${InlineSpinner} size="xs" /> ${label} 불러오는 중… · 마지막 조회 표시 중
        </div>`
    }
    return html`
      <div className="kp-empty" role="status">
        <${InlineSpinner} size="xs" /> ${label} 불러오는 중…
      </div>`
  }
  if (read.error !== null) return html`
    <div className="kp-lifecycle-bar">
      <span className="ap-error" role="alert">
        ${label} 조회 실패 · ${read.error}${previous ? ' · 마지막 조회 표시 중' : ''}
      </span>
      <button type="button" className="btn-ghost" onClick=${() => void read.refresh()}>${label} 다시 불러오기</button>
    </div>`
  if (!read.received) return html`<div className="kp-empty">${label} 조회 대기</div>`
  return null
}
