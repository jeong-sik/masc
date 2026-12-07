import { html } from '../../lib/html'
import { type ReactElement, useEffect, useRef, useState, type SyntheticEvent } from 'react'
import { enumerateMicrophones, startMicLevelProbe } from '../../lib/microphone'
import { resetMicrophonePrefs, updateUserPrefs, userPrefs } from '../../lib/user-prefs'

export function MicrophonePrefsPanel(): ReactElement {
  const prefs = userPrefs.value
  const [devices, setDevices] = useState<MediaDeviceInfo[]>([])
  const [deviceError, setDeviceError] = useState<string | null>(null)
  const [refreshingDevices, setRefreshingDevices] = useState(false)
  const [micTesting, setMicTesting] = useState(false)
  const [micLevel, setMicLevel] = useState(0)
  const [micError, setMicError] = useState<string | null>(null)
  const probeRef = useRef<AbortController | null>(null)

  const refreshDevices = async () => {
    setRefreshingDevices(true)
    setDeviceError(null)
    try {
      setDevices(await enumerateMicrophones())
    } catch (err) {
      setDeviceError(err instanceof Error ? err.message : String(err))
    } finally {
      setRefreshingDevices(false)
    }
  }

  useEffect(() => {
    void refreshDevices()
    return () => {
      probeRef.current?.abort()
      probeRef.current = null
    }
  }, [])

  const handleToggleMicTest = async () => {
    if (probeRef.current) {
      probeRef.current?.abort()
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
      onLevel: (rms) => setMicLevel(rms),
      onError: setMicError,
    })
    if (probeRef.current !== controller) {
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

  return html`
    <section
      className="wka-card up-panel"
      data-testid="settings-microphone-prefs-panel"
      aria-label="마이크 설정"
    >
      <div className="up-header">
        <div className="up-header-meta">
          <h3 className="up-title">마이크 설정</h3>
          <p className="up-subtitle">입력 장치와 음성 처리를 선택하고 마이크 입력 레벨을 확인합니다.</p>
        </div>
        <button
          type="button"
          className="btn-ghost"
          data-testid="mic-reset-btn"
          onClick=${() => resetMicrophonePrefs()}
        >
          마이크 설정 초기화
        </button>
      </div>

      <div className="up-section">
        <div className="up-section-title">
          <span>입력 장치 및 테스트</span>
          <button
            type="button"
            className="btn-ghost"
            disabled=${refreshingDevices}
            onClick=${() => { void refreshDevices() }}
          >
            ${refreshingDevices ? '조회 중…' : '장치 새로고침'}
          </button>
        </div>

        <label className="up-device-row">
          <span className="up-toggle-label">입력 장치 (Microphone)</span>
          <select
            className="up-select"
            aria-label="마이크 입력 장치"
            value=${prefs.inputDeviceId}
            onChange=${(e: SyntheticEvent) => {
              updateUserPrefs({ inputDeviceId: (e.currentTarget as HTMLSelectElement).value })
            }}
          >
            <option value="">시스템 기본값</option>
            ${prefs.inputDeviceId && !devices.some((device) => device.deviceId === prefs.inputDeviceId)
              ? html`<option value=${prefs.inputDeviceId}>선택한 마이크를 찾을 수 없음 (시스템 기본값 사용)</option>`
              : null}
            ${devices.map((dev, index) => html`
              <option key=${dev.deviceId} value=${dev.deviceId}>${dev.label.trim() || `마이크 ${index + 1}`}</option>
            `)}
          </select>
        </label>

        ${deviceError && html`
          <div className="ap-inline-alert ap-inline-alert--warn" role="alert">
            장치 목록 조회 오류: ${deviceError}
          </div>
        `}

        <div className="up-toggle-row">
          <div className="up-vu-wrap">
            <button
              type="button"
              className=${micTesting ? 'btn-primary' : 'btn-ghost'}
              data-testid="mic-test-btn"
              onClick=${() => { void handleToggleMicTest() }}
            >
              ${micTesting ? '마이크 테스트 중지' : '마이크 테스트 시작'}
            </button>
            <div
              className="up-vu-meter"
              role="meter"
              aria-label="마이크 입력 레벨"
              aria-valuemin="0"
              aria-valuemax="100"
              aria-valuenow=${Math.round(micLevel * 100)}
            >
              <div className="up-vu-bar" style=${{ width: `${Math.round(micLevel * 100)}%` }} />
            </div>
            <span className="mono up-vu-pct">
              ${Math.round(micLevel * 100)}%
            </span>
          </div>
        </div>

        ${micError && html`
          <div className="ap-inline-alert ap-inline-alert--warn" role="alert">
            ${micError}
          </div>
        `}

        <div className="up-toggle-list">
          <label className="up-toggle-row">
            <span className="up-toggle-info">
              <span className="up-toggle-label">소음 억제 (Noise Suppression)</span>
              <span className="up-toggle-hint">WebRTC 배경 잡음 필터링</span>
            </span>
            <input
              type="checkbox"
              aria-label="소음 억제"
              checked=${prefs.noiseSuppression}
              onChange=${(e: SyntheticEvent) => {
                updateUserPrefs({ noiseSuppression: (e.currentTarget as HTMLInputElement).checked })
              }}
            />
          </label>

          <label className="up-toggle-row">
            <span className="up-toggle-info">
              <span className="up-toggle-label">에코 제거 (Echo Cancellation)</span>
              <span className="up-toggle-hint">스피커 출력이 마이크로 되돌아오는 현상 억제</span>
            </span>
            <input
              type="checkbox"
              aria-label="에코 제거"
              checked=${prefs.echoCancellation}
              onChange=${(e: SyntheticEvent) => {
                updateUserPrefs({ echoCancellation: (e.currentTarget as HTMLInputElement).checked })
              }}
            />
          </label>

          <label className="up-toggle-row">
            <span className="up-toggle-info">
              <span className="up-toggle-label">자동 게인 제어 (Auto Gain Control)</span>
              <span className="up-toggle-hint">마이크 입력 음량을 일정하게 자동 보정</span>
            </span>
            <input
              type="checkbox"
              aria-label="자동 게인 제어"
              checked=${prefs.autoGainControl}
              onChange=${(e: SyntheticEvent) => {
                updateUserPrefs({ autoGainControl: (e.currentTarget as HTMLInputElement).checked })
              }}
            />
          </label>
        </div>
      </div>

    </section>
  `
}
