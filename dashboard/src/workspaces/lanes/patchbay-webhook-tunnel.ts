/** The public HTTPS tunnel of the webhook receiver, as a screen reads it and turns it on and off. */

import { useCallback, useEffect, useEffectEvent, useState } from 'react'
import type { ApiError } from '../../core'
import type { Result } from '../../lib/result'
import { useLatestRead, useOneWrite } from '../../lib/use-request'
import { pushShellToast } from '../../shell/shell-state'
import {
  fetchWebhookTunnelStatus,
  startWebhookTunnel,
  stopWebhookTunnel,
  type WebhookTunnelProviderId,
  type WebhookTunnelStatus,
} from '../runtime/addon-webhooks'

/** How often a screen asks again, so a tunnel process that died is not
 *  shown as running until someone presses a button. */
const REFRESH_MS = 10_000
/** Bound each read below the refresh cadence so a hung server surfaces a
 *  read failure instead of leaving a stale running badge on screen. */
const READ_TIMEOUT_MS = 8_000

type TunnelAction = 'start' | 'stop'

/** A start or stop that did not go through. */
interface ActionFailure {
  readonly action: TunnelAction
  readonly message: string
}

/** Whether a tunnel in this state still offers the action that failed. Once it
 *  does not, the failure belongs to an earlier cycle and is dropped, so it
 *  cannot come back later and hide the reason the tunnel gives itself. */
function stillOffered(action: TunnelAction, status: WebhookTunnelStatus): boolean {
  switch (action) {
    case 'start':
      return status.state === 'stopped' && !usesConfiguredAddress(status)
    case 'stop':
      return status.state === 'running' || status.state === 'starting'
  }
}

function failureLine({ action, message }: ActionFailure, status: WebhookTunnelStatus): string {
  switch (action) {
    case 'start':
      return `터널을 열지 못했습니다: ${message}`
    case 'stop':
      return status.state === 'starting'
        ? `터널 열기를 중단하지 못했습니다: ${message}`
        : `터널을 닫지 못했습니다: ${message}`
  }
}

/** The server has a public address of its own, so no tunnel is needed. */
export function usesConfiguredAddress(status: WebhookTunnelStatus): boolean {
  return status.state !== 'running' && status.effectiveSource === 'configured' && status.effectivePublicOrigin !== null
}

export interface WebhookTunnel {
  /** The last state read. It stays when a later read fails. */
  readonly status: WebhookTunnelStatus | null
  /** Why the state could not be read just now. */
  readonly readError: string | null
  /** This server has no tunnel to open. */
  readonly unsupported: boolean
  /** Why the last start or stop did not go through. */
  readonly failure: string | null
  readonly installed: WebhookTunnelStatus['availableProviders']
  /** The tool a start uses. `null` when none is installed. */
  readonly provider: WebhookTunnelProviderId | null
  readonly pickProvider: (provider: WebhookTunnelProviderId) => void
  /** A read the operator asked for is running. */
  readonly rereading: boolean
  /** A start or a stop is running. */
  readonly changing: boolean
  readonly changeInFlight: () => boolean
  readonly reread: () => void
  readonly start: () => void
  readonly stop: () => void
}

/** Reads nothing while `watching` is false. */
export function useWebhookTunnel(watching: boolean): WebhookTunnel {
  const [status, setStatus] = useState<WebhookTunnelStatus | null>(null)
  const [readError, setReadError] = useState<string | null>(null)
  const [unsupported, setUnsupported] = useState(false)
  const [failure, setFailure] = useState<ActionFailure | null>(null)
  const [picked, setPicked] = useState<WebhookTunnelProviderId | null>(null)
  const [asked, setAsked] = useState(false)
  const { loading, run: read, drop: dropRead } = useLatestRead()
  const change = useOneWrite<TunnelAction>()

  const show = useCallback((next: WebhookTunnelStatus) => {
    setStatus(next)
    setReadError(null)
    setFailure((held) => (held !== null && stillOffered(held.action, next) ? held : null))
  }, [])

  const readStatus = useCallback((byOperator: boolean) => {
    setAsked(byOperator)
    return read(async (signal, wanted) => {
      const result = await fetchWebhookTunnelStatus(signal, { timeoutMs: READ_TIMEOUT_MS })
      if (!wanted()) return
      if (result.ok) show(result.value)
      else if (result.error.status === 404) {
        setUnsupported(true)
        setStatus(null)
        setReadError(null)
      } else setReadError(result.error.message)
    })
  }, [read, show])

  const refresh = useEffectEvent(() => {
    if (!document.hidden && !change.inFlight()) void readStatus(false)
  })
  // The tunnel process is outside the page: ask while it is on screen.
  useEffect(() => {
    if (!watching || unsupported) return
    void readStatus(false)
    const timer = window.setInterval(() => refresh(), REFRESH_MS)
    return () => window.clearInterval(timer)
  }, [watching, unsupported, readStatus])

  const installed = status?.availableProviders.filter((p) => p.installed) ?? []
  const provider = installed.find((p) => p.id === picked)?.id ?? installed[0]?.id ?? null

  const apply = (
    action: TunnelAction,
    request: () => Promise<Result<WebhookTunnelStatus, ApiError>>,
    onDone: (status: WebhookTunnelStatus) => void,
  ) => void change.run(action, async (wanted) => {
    setFailure(null)
    // A read that started before the answer must not overwrite it.
    dropRead()
    const result = await request()
    if (!wanted()) return
    if (result.ok) {
      show(result.value)
      onDone(result.value)
      return
    }
    setFailure({ action, message: result.error.message })
    void readStatus(false)
  })

  return {
    status,
    readError,
    unsupported,
    failure: failure !== null && status !== null ? failureLine(failure, status) : null,
    installed,
    provider,
    pickProvider: setPicked,
    rereading: asked && loading,
    changing: change.running !== null,
    changeInFlight: change.inFlight,
    reread: () => void readStatus(true),
    start: () => apply('start', () => startWebhookTunnel(provider), ({ publicOrigin }) => {
      if (publicOrigin !== null) pushShellToast(`공개 HTTPS 터널을 열었습니다: ${publicOrigin}`, 'success')
    }),
    stop: () => apply('stop', stopWebhookTunnel, () => pushShellToast('공개 HTTPS 터널을 닫았습니다.', 'info')),
  }
}
