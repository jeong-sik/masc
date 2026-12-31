/** Account → 프로필 · 화면: the microphone this browser uses, and how it cleans the sound. */

import { type ReactElement, type SyntheticEvent, useEffect, useRef, useState } from 'react'
import { RefreshButton } from '../../components/primitives/refresh-button'
import { html } from '../../lib/html'
import { enumerateMicrophones, startMicLevelProbe } from '../../lib/microphone'
import { resetMicrophonePrefs, updateUserPrefs, userPrefs } from '../../lib/user-prefs'
import { PrefRow } from './pref-row'

const CLEANING = [
  { pref: 'noiseSuppression', name: '주변 소음 줄이기' },
  { pref: 'echoCancellation', name: '스피커 소리 되돌아옴 막기' },
  { pref: 'autoGainControl', name: '말소리 크기 고르게' },
] as const

export function MicrophonePanel(): ReactElement {
  const prefs = userPrefs.value
  const [devices, setDevices] = useState<MediaDeviceInfo[]>([])
  const [deviceError, setDeviceError] = useState<string | null>(null)
  const [micTesting, setMicTesting] = useState(false)
  const [micLevel, setMicLevel] = useState(0)
  const [micError, setMicError] = useState<string | null>(null)
  const probeRef = useRef<AbortController | null>(null)
  const mountedRef = useRef(true)
  const enumSeqRef = useRef(0)

  const refreshDevices = async () => {
    const seq = ++enumSeqRef.current
    setDeviceError(null)
    try {
      const list = await enumerateMicrophones()
      if (!mountedRef.current || seq !== enumSeqRef.current) return
      setDevices(list)
    } catch (err) {
      if (!mountedRef.current || seq !== enumSeqRef.current) return
      setDeviceError(err instanceof Error ? err.message : String(err))
    }
  }

  useEffect(() => {
    mountedRef.current = true
    void refreshDevices()
    return () => {
      mountedRef.current = false
      enumSeqRef.current += 1
      probeRef.current?.abort()
      probeRef.current = null
    }
  }, [])

  const handleToggleMicTest = async () => {
    if (probeRef.current) {
      probeRef.current.abort()
      probeRef.current = null
      setMicTesting(false)
      setMicLevel(0)
      return
    }
    setMicError(null)
    setMicTesting(true)
    const controller = new AbortController()
    probeRef.current = controller
    const handle = await startMicLevelProbe({
      signal: controller.signal,
      onLevel: (rms) => {
        if (mountedRef.current && probeRef.current === controller) setMicLevel(rms)
      },
      onError: (message) => {
        if (mountedRef.current && probeRef.current === controller) setMicError(message)
      },
    })
    if (!mountedRef.current || probeRef.current !== controller) {
      handle?.stop()
      return
    }
    if (!handle) {
      probeRef.current = null
      setMicTesting(false)
      return
    }
    void refreshDevices()
  }

  const chosenIsMissing = prefs.inputDeviceId !== '' && !devices.some((device) => device.deviceId === prefs.inputDeviceId)
  const level = Math.round(micLevel * 100)

  return html`
    <section className="ap-card" data-testid="account-microphone" aria-labelledby="account-microphone-title">
      <header className="ap-card-head">
        <h2 id="account-microphone-title" className="ap-card-title">이 브라우저의 마이크</h2>
        <button type="button" className="btn-ghost" onClick=${() => resetMicrophonePrefs()}>마이크를 처음 값으로</button>
      </header>
      <div className="up-rows">
        <${PrefRow} name="쓸 마이크">
          <select
            className="ap-select"
            aria-label="쓸 마이크"
            value=${prefs.inputDeviceId}
            onChange=${(e: SyntheticEvent<HTMLSelectElement>) => updateUserPrefs({ inputDeviceId: e.currentTarget.value })}
          >
            <option value="">시스템 기본값</option>
            ${chosenIsMissing && html`<option value=${prefs.inputDeviceId}>고른 마이크가 없어 시스템 기본값을 씁니다</option>`}
            ${devices.map((device, index) => html`
              <option key=${device.deviceId} value=${device.deviceId}>${device.label.trim() || `마이크 ${index + 1}`}</option>
            `)}
          </select>
          <${RefreshButton} onRefresh=${refreshDevices} />
          ${deviceError && html`<div className="ap-inline-alert ap-inline-alert--warn" role="alert">마이크 목록을 읽지 못했습니다: ${deviceError}</div>`}
        <//>
        <${PrefRow} name="소리 확인">
          <button
            type="button"
            className="btn-ghost"
            data-testid="mic-test-btn"
            aria-pressed=${micTesting}
            onClick=${() => { void handleToggleMicTest() }}
          >
            ${micTesting ? '그만 듣기' : '말해 보기'}
          </button>
          ${micTesting && html`
            <div className="up-vu-meter" role="meter" aria-label="마이크 소리 크기" aria-valuemin="0" aria-valuemax="100" aria-valuenow=${level}>
              <div className="up-vu-bar" style=${{ width: `${level}%` }} />
            </div>
          `}
          ${micError && html`<div className="ap-inline-alert ap-inline-alert--warn" role="alert">${micError}</div>`}
        <//>
        ${CLEANING.map(({ pref, name }) => html`
          <${PrefRow} key=${pref} name=${name}>
            <label className="ap-touch-label">
              <input
                type="checkbox"
                aria-label=${name}
                checked=${prefs[pref]}
                onChange=${(e: SyntheticEvent<HTMLInputElement>) => updateUserPrefs({ [pref]: e.currentTarget.checked })}
              />
              <span>${prefs[pref] ? '켜짐' : '꺼짐'}</span>
            </label>
          <//>
        `)}
      </div>
    </section>
  `
}
