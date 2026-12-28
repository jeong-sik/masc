/**
 * The notification panel's part about receiving waits with the dashboard
 * closed: this browser's button, and the browsers the server pushes to
 * (docs/rfc/RFC-a-wait-reaches-the-operator-with-the-dashboard-closed.md
 * section 3.7). Shown to an Admin: the server answers only an Admin.
 */

import { type ReactElement, type SyntheticEvent, useEffect, useState } from 'react'
import { sessionEpoch } from '../../core/auth'
import { formatRelativeTime } from '../../lib/format-time'
import { html } from '../../lib/html'
import type { Result } from '../../lib/result'
import {
  loadPushDevices,
  pushUnavailable,
  receiveOnThisDevice,
  stopReceiving,
  type PushDevice,
  type PushDevices,
  type PushDevicesMissing,
  type PushUnavailable,
} from './web-push-device'

const UNAVAILABLE_TEXT: Readonly<Record<PushUnavailable, string>> = {
  'insecure-origin': '이 주소는 HTTPS나 localhost가 아니라서 대시보드를 닫으면 알림을 받을 수 없습니다.',
  'no-service-worker': '이 브라우저는 대시보드를 닫으면 알림을 받을 수 없습니다.',
  'no-push': '이 브라우저는 대시보드를 닫으면 알림을 받을 수 없습니다. iPhone·iPad는 Safari의 「홈 화면에 추가」로 연 대시보드에서 받습니다.',
}

type Loaded =
  | { readonly kind: 'loading' }
  | PushDevicesMissing
  | { readonly kind: 'loaded'; readonly value: PushDevices }

/** The push service a subscription goes through, by its host. */
function pushServiceName(origin: string): string {
  try {
    return new URL(origin).host
  } catch {
    return origin
  }
}

export function PushDevicesSection(): ReactElement | null {
  return html`<${SessionDevices} key=${sessionEpoch.value} />`
}

function SessionDevices(): ReactElement | null {
  const unavailable = pushUnavailable()
  const [loaded, setLoaded] = useState<Loaded>({ kind: 'loading' })
  const [reload, setReload] = useState(0)
  const [busy, setBusy] = useState(false)
  const [refusal, setRefusal] = useState<string | null>(null)

  // The key is read when the panel opens: the click must reach `subscribe`
  // with nothing fetched in between.
  useEffect(() => {
    const controller = new AbortController()
    void loadPushDevices(controller.signal).then((result) => {
      if (controller.signal.aborted) return
      setLoaded(result.ok ? { kind: 'loaded', value: result.value } : result.error)
    })
    return () => controller.abort()
  }, [reload])

  const act = async (run: () => Promise<Result<unknown, string>>): Promise<void> => {
    setBusy(true)
    setRefusal(null)
    const result = await run()
    if (!result.ok) setRefusal(result.error)
    setBusy(false)
    setReload((count) => count + 1)
  }

  if (loaded.kind === 'loading' || loaded.kind === 'absent') return null
  if (loaded.kind === 'failed') {
    return html`<section className="ap-notif-push-devices" data-testid="push-devices">
      <p className="ap-muted ap-notif-push-note">받는 기기를 읽지 못했습니다: ${loaded.message}</p>
    </section>`
  }
  const view = loaded.value
  const { devices, browser } = view
  const thisDevice = browser.kind === 'on' ? browser.device : null
  const stop = (device: PushDevice) => (event: SyntheticEvent) => {
    event.stopPropagation()
    void act(() => stopReceiving(device, view))
  }

  return html`
    <section className="ap-notif-push-devices" data-testid="push-devices">
      ${unavailable !== null
        ? html`<p className="ap-muted ap-notif-push-note" data-testid="push-devices-unavailable">${UNAVAILABLE_TEXT[unavailable]}</p>`
        : browser.kind === 'unknown' || browser.kind === 'cannot_register'
          ? html`<p className="ap-muted ap-notif-push-note" role="alert">${browser.message}</p>`
        : thisDevice === null
          ? html`<p className="ap-muted ap-notif-push-note">
              이 기기는 지금 받지 않습니다.
              <button
                type="button"
                className="btn-ghost"
                disabled=${busy}
                data-testid="push-devices-receive"
                onClick=${(event: SyntheticEvent) => {
                  event.stopPropagation()
                  void act(() => receiveOnThisDevice(view))
                }}
              >이 기기에서도 받기</button>
            </p>`
          : html`<p className="ap-muted ap-notif-push-note">
              이 기기는 대시보드를 닫아도 기다리는 일을 받습니다.
              <button type="button" className="btn-ghost" disabled=${busy} data-testid="push-devices-stop" onClick=${stop(thisDevice)}>
                이 기기에서 그만 받기
              </button>
            </p>`}
      ${refusal !== null && html`<p className="ap-notif-push-note" role="alert" data-testid="push-devices-refusal">${refusal}</p>`}
      ${devices.length > 0 && html`
        <ul className="ap-qpeek-list" aria-label="받는 기기">
          ${devices.map((device) => html`
            <li key=${device.id} className="ap-qpeek-card" data-testid="push-device">
              <span className="ap-qpeek-card-top">
                <span>${pushServiceName(device.origin)}${device.id === thisDevice?.id ? ' · 이 기기' : ''}</span>
                <span className="mono ap-muted tnum">${formatRelativeTime(device.savedAt)}</span>
              </span>
              <span className="ap-qpeek-card-text">${device.account}</span>
              <button type="button" className="btn-ghost" disabled=${busy || browser.kind === 'unknown'} onClick=${stop(device)}>지우기</button>
            </li>
          `)}
        </ul>
      `}
    </section>
  `
}
