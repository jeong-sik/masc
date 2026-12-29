/**
 * The notification panel's part about receiving waits with the dashboard
 * closed: this browser's button, and the browsers the server pushes to
 * (docs/rfc/RFC-a-wait-reaches-the-operator-with-the-dashboard-closed.md
 * section 3.7). Shown to an Admin: the server answers only an Admin.
 */

import { type ReactElement, type SyntheticEvent, useEffect, useRef, useState } from 'react'
import { sessionEpoch } from '../../core/auth'
import { currentUiLang, tCommon, type BilingualCopy, type UiLang } from '../../lib/copy'
import { unixSecondsToDate } from '../../lib/format-time'
import { html } from '../../lib/html'
import { preventRepeatedEnter } from '../../lib/keyboard'
import type { Result } from '../../lib/result'
import {
  loadPushDevices,
  pushUnavailable,
  receiveOnThisDevice,
  stopReceiving,
  type PushDevice,
  type PushDeviceError,
  type PushDevices,
  type PushDevicesMissing,
  type PushUnavailable,
} from './web-push-device'

const UNAVAILABLE_TEXT: Readonly<Record<PushUnavailable, BilingualCopy>> = {
  'insecure-origin': {
    ko: '이 주소는 HTTPS나 localhost가 아니라서 대시보드를 닫으면 알림을 받을 수 없습니다.',
    en: 'Open the dashboard over HTTPS or on localhost to receive notifications while the dashboard is closed.',
  },
  'no-service-worker': {
    ko: '이 브라우저는 대시보드를 닫으면 알림을 받을 수 없습니다.',
    en: 'This browser cannot receive notifications while the dashboard is closed.',
  },
  'no-push': {
    ko: '이 브라우저는 대시보드를 닫으면 알림을 받을 수 없습니다. iPhone·iPad는 Safari의 「홈 화면에 추가」로 연 대시보드에서 받습니다.',
    en: 'This browser cannot receive notifications while the dashboard is closed. On iPhone or iPad, use Add to Home Screen in Safari and open the dashboard from there.',
  },
}

const savedTime = (lang: UiLang) => new Intl.DateTimeFormat(lang, { dateStyle: 'medium', timeStyle: 'medium' })
const SAVED_TIME = { ko: savedTime('ko'), en: savedTime('en') }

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
  const lang = currentUiLang()
  const unavailable = pushUnavailable()
  const [loaded, setLoaded] = useState<Loaded>({ kind: 'loading' })
  const [reload, setReload] = useState(0)
  const [busy, setBusy] = useState(false)
  const [refusal, setRefusal] = useState<PushDeviceError | null>(null)
  const mountedRef = useRef(true)
  const busyRef = useRef(false)

  useEffect(() => {
    mountedRef.current = true
    return () => {
      mountedRef.current = false
    }
  }, [])

  // The key is read when the panel opens: the click must reach `subscribe`
  // with nothing fetched in between.
  useEffect(() => {
    const controller = new AbortController()
    void loadPushDevices(controller.signal).then((result) => {
      if (controller.signal.aborted || !mountedRef.current) return
      setLoaded(result.ok ? { kind: 'loaded', value: result.value } : result.error)
      busyRef.current = false
      setBusy(false)
    }, () => {
      if (controller.signal.aborted || !mountedRef.current) return
      busyRef.current = false
      setBusy(false)
    })
    return () => controller.abort()
  }, [reload])

  const act = async (run: () => Promise<Result<unknown, PushDeviceError>>): Promise<void> => {
    if (busyRef.current) return
    busyRef.current = true
    setBusy(true)
    setRefusal(null)
    let reloading = false
    try {
      const result = await run()
      if (!mountedRef.current) return
      if (!result.ok) setRefusal(result.error)
      // Until the read completes the buttons still point at the old list.
      reloading = true
      setReload((count) => count + 1)
    } finally {
      if (!reloading) {
        busyRef.current = false
        if (mountedRef.current) setBusy(false)
      }
    }
  }

  if (loaded.kind === 'loading' || loaded.kind === 'absent') return null
  // The account server has no GraphQL endpoint. A 404 on a later read
  // must still explain what happened to controls the user already saw.
  if (loaded.kind === 'not_found' && reload === 0) return null
  const refusalNote = refusal !== null && html`
    <p className="ap-notif-push-note" role="alert" data-testid="push-devices-refusal">
      ${typeof refusal === 'string' ? refusal : refusal[lang]}
    </p>`
  if (loaded.kind !== 'loaded') {
    return html`<section className="ap-notif-push-devices" data-testid="push-devices">
      ${refusalNote}
      <p className="ap-muted ap-notif-push-note" role="alert">
        ${lang === 'en' ? 'Could not load receiving devices.' : '받는 기기를 읽지 못했습니다.'} ${loaded.message}
      </p>
      <button type="button" className="btn-ghost" disabled=${busy} onClick=${() => {
        if (busyRef.current) return
        busyRef.current = true
        setBusy(true)
        setReload(count => count + 1)
      }}>${tCommon('reload', lang)}</button>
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
        ? html`<p className="ap-muted ap-notif-push-note" data-testid="push-devices-unavailable">${UNAVAILABLE_TEXT[unavailable][lang]}</p>`
        : browser.kind === 'unknown' || browser.kind === 'cannot_register'
          ? html`<p className="ap-muted ap-notif-push-note" role="alert">${browser.message[lang]}</p>`
        : thisDevice === null
          ? html`<p className="ap-muted ap-notif-push-note">
              ${lang === 'en' ? 'This device does not receive notifications when the dashboard is closed.' : '이 기기는 지금 받지 않습니다.'}
              <button
                type="button"
                className="btn-ghost"
                disabled=${busy}
                data-testid="push-devices-receive"
                onClick=${(event: SyntheticEvent) => {
                  event.stopPropagation()
                  void act(() => receiveOnThisDevice(view))
                }}
              >${lang === 'en' ? 'Receive on this device' : '이 기기에서도 받기'}</button>
            </p>`
          : html`<p className="ap-muted ap-notif-push-note">
              ${lang === 'en' ? 'This device receives requests even when the dashboard is closed.' : '이 기기는 대시보드를 닫아도 기다리는 일을 받습니다.'}
              <button type="button" className="btn-ghost" disabled=${busy} data-testid="push-devices-stop" onClick=${stop(thisDevice)}>
                ${lang === 'en' ? 'Stop receiving on this device' : '이 기기에서 그만 받기'}
              </button>
            </p>`}
      ${refusalNote}
      ${devices.length > 0 && html`
        <ul className="ap-qpeek-list" aria-label=${lang === 'en' ? 'Receiving devices' : '받는 기기'}>
          ${devices.map((device) => {
            const here = lang === 'en' ? 'this device' : '이 기기'
            const service = pushServiceName(device.origin)
            const name = device.id === thisDevice?.id ? `${service} · ${here}` : service
            const remove = lang === 'en' ? 'Remove' : '지우기'
            const registration = `${lang === 'en' ? 'Registration ID' : '등록 ID'} ${device.id}`
            const saved = unixSecondsToDate(device.savedAt)
            return html`<li key=${device.id} className="ap-qpeek-card" data-testid="push-device">
              <span className="ap-qpeek-card-top">
                <span>${name}</span>
                ${Number.isFinite(saved.getTime())
                  ? html`<time className="mono ap-muted tnum" dateTime=${saved.toISOString()}>${SAVED_TIME[lang].format(saved)}</time>`
                  : html`<span>${lang === 'en' ? 'Unknown save time' : '등록 시각 미확인'}</span>`}
              </span>
              <span className="ap-qpeek-card-top">
                <span className="ap-qpeek-card-text">${device.account}</span>
                <span className="ap-qpeek-card-text mono">${registration}</span>
              </span>
              <button type="button" className="btn-ghost" disabled=${busy || browser.kind === 'unknown'}
                aria-busy=${busy}
                aria-label=${`${remove} · ${name} · ${device.account} · ${registration}`}
                onKeyDown=${preventRepeatedEnter}
                onClick=${stop(device)}>${remove}</button>
            </li>`
          })}
        </ul>
      `}
    </section>
  `
}
