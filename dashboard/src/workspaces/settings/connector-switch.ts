// Turns a messenger off and on: the button in the head of its block, and what the block then says.

import { useEffect, useRef, useState, type KeyboardEvent as ReactKeyboardEvent, type ReactElement } from 'react'
import type { GateConnectorRow } from '../../api/schemas/gate-connectors'
import { currentSessionEpoch, isEpochCurrent, sessionEpoch } from '../../core/auth'
import { apiMutate } from '../../core/transport'
import { canRestoreFocus, deepestActiveElement } from '../../lib/focus-scope'
import { html } from '../../lib/html'
import { isDismissEscape, preventRepeatedEnter } from '../../lib/keyboard'
import { pushShellToast } from '../../shell/shell-state'
import { configInvalidReason, isConnectorDisabled } from './connector-status'

/** Why the server did not switch the connector, or null when it did. */
async function switchConnector(connectorId: string, enabled: boolean): Promise<string | null> {
  const res = await apiMutate<{ readonly ok?: boolean; readonly error?: string }>(
    'POST',
    `/api/v1/gate/connector/${encodeURIComponent(connectorId)}/enabled`,
    { enabled },
  )
  if (!res.ok) return res.error.message
  if (res.value?.ok === false) return res.value.error?.trim() || '서버가 요청을 완료하지 못했습니다.'
  return null
}

export interface ConnectorSwitch {
  /** Turns the connector off. Null when it is off, or the person may not. */
  readonly offButton: ReactElement | null
  /** Asks before turning it off, says that it is off and turns it on, and says what failed. */
  readonly notice: ReactElement
}

export function useConnectorSwitch({
  row,
  canAdmin,
  testPrefix,
  onMutated,
}: {
  readonly row: GateConnectorRow
  readonly canAdmin: boolean
  readonly testPrefix: string
  readonly onMutated: () => void
}): ConnectorSwitch {
  const { connector_id: connectorId, display_name: name } = row
  const off = isConnectorDisabled(row)
  const invalidReason = configInvalidReason(row)
  // The switch itself: off or unreadable. A startup rejection leaves it on.
  const flagOff = row.gateway?.enabled === false

  const [busy, setBusy] = useState(false)
  const [asking, setAsking] = useState(false)
  const [error, setError] = useState<string | null>(null)
  // The request this screen waits for. A request it no longer waits for changes nothing here.
  const flight = useRef<symbol | null>(null)
  const offButtonRef = useRef<HTMLButtonElement>(null)
  const confirmBarRef = useRef<HTMLDivElement>(null)

  // Read the signal in render, so a session change renders this again.
  const epoch = sessionEpoch.value
  useEffect(() => {
    flight.current = null
    setBusy(false)
    setAsking(false)
    setError(null)
    return () => { flight.current = null }
  }, [connectorId, canAdmin, epoch])

  useEffect(() => {
    setAsking(false)
    setError(null)
  }, [off, invalidReason])

  const turn = async (enabled: boolean) => {
    if (!canAdmin || flight.current !== null) return
    const mine = Symbol(connectorId)
    const startEpoch = currentSessionEpoch()
    flight.current = mine
    setBusy(true)
    setError(null)
    const failure = await switchConnector(connectorId, enabled)
    if (!isEpochCurrent(startEpoch)) return
    // The parent owns the connector list, so it hears of the change even when this screen is gone.
    if (failure === null) onMutated()
    if (flight.current !== mine) return
    flight.current = null
    setBusy(false)
    if (failure !== null) {
      setError(`${name} ${enabled ? '켜기' : '끄기'} 실패: ${failure}`)
      return
    }
    setAsking(false)
    pushShellToast(enabled ? `${name} 연결을 켰습니다.` : `${name} 연결을 껐습니다.`, 'success')
  }

  const canTurnOff = canAdmin && !off && !flagOff
  const cancelAsking = () => {
    const active = deepestActiveElement()
    const shouldRestore = canRestoreFocus(offButtonRef.current) || (confirmBarRef.current?.contains(active) ?? false)
    setAsking(false)
    setError(null)
    if (shouldRestore && offButtonRef.current?.isConnected) {
      offButtonRef.current.focus()
    }
  }
  const onButton = html`
    <div className="conn-row-actions">
      <button
        type="button"
        className="btn-primary btn-sm"
        data-testid=${`${testPrefix}-enable-btn`}
        disabled=${busy}
        onClick=${() => void turn(true)}
      >
        ${busy ? '켜는 중…' : `${name} 켜기`}
      </button>
    </div>
  `

  return {
    offButton: canTurnOff
      ? html`
          <button
            ref=${offButtonRef}
            type="button"
            className="btn-ghost btn-sm"
            data-testid=${`${testPrefix}-disable-btn`}
            aria-expanded=${asking}
            disabled=${busy}
            onClick=${() => {
              setAsking(true)
              setError(null)
            }}
          >
            ${name} 끄기
          </button>
        `
      : null,
    notice: html`
      ${canTurnOff && asking && html`
        <div
          ref=${confirmBarRef}
          className="conn-confirm-bar"
          role="region"
          aria-label=${`${name} 끄기 확인`}
          data-testid=${`${testPrefix}-disable-confirm-bar`}
          onKeyDown=${(e: ReactKeyboardEvent) => {
            if (!isDismissEscape(e)) return
            e.preventDefault()
            e.stopPropagation()
            e.nativeEvent.stopPropagation()
            if (busy) return
            cancelAsking()
          }}
        >
          <span className="conn-confirm-text">끄면 ${name} 메시지를 받지도, 답하지도 않습니다.</span>
          <div className="conn-row-actions">
            <button
              type="button"
              className="btn-danger btn-sm"
              data-testid=${`${testPrefix}-disable-confirm-btn`}
              disabled=${busy}
              onKeyDown=${preventRepeatedEnter}
              onClick=${() => void turn(false)}
            >
              ${busy ? '끄는 중…' : '끄기'}
            </button>
            <button
              type="button"
              className="btn-ghost btn-sm"
              data-testid=${`${testPrefix}-disable-cancel-btn`}
              disabled=${busy}
              onClick=${cancelAsking}
            >
              취소
            </button>
          </div>
        </div>
      `}

      ${off && html`
        <div className="conn-disabled-callout" data-testid=${`${testPrefix}-disabled-callout`}>
          <div className="conn-disabled-callout-body">
            <strong className="conn-disabled-callout-title">${name} 연결이 꺼져 있습니다</strong>
            ${!canAdmin && html`
              <p className="conn-disabled-callout-desc" data-testid=${`${testPrefix}-disabled-readonly-note`}>관리자가 이 화면에서 켤 수 있습니다.</p>
            `}
          </div>
          ${canAdmin && onButton}
        </div>
      `}

      ${invalidReason !== null && html`
        <div className="conn-disabled-callout" data-testid=${`${testPrefix}-config-invalid-callout`}>
          <div className="conn-disabled-callout-body" role="alert">
            <strong className="conn-disabled-callout-title">${name} 설정 오류</strong>
            <p className="conn-disabled-callout-desc">${invalidReason}</p>
          </div>
          ${canAdmin && flagOff && onButton}
        </div>
      `}

      ${error !== null && html`
        <div role="alert" className="ap-error" data-testid=${`${testPrefix}-toggle-error`}>${error}</div>
      `}
    `,
  }
}
