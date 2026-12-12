/**
 * Host disk pressure in words, and the line the Sandboxes tab puts first
 * while the disk needs a hand (RFC runtime-and-infra-screens D5, rule 1).
 */

import { html } from '../../lib/html'
import { useMemo } from 'react'
import type { SentCode } from '../../lib/wire-decode'
import {
  classifyDiskPressure,
  decodeDiskObservation,
  type DiskPressureLevel,
  type DiskStatusReason,
} from '../../shell/shell-state'

export type DiskTone = 'ok' | 'warn' | 'bad' | 'muted'

export function pressureTone(level: DiskPressureLevel, hasData: boolean): DiskTone {
  if (!hasData) return 'muted'
  switch (level) {
    case 'ok':
      return 'ok'
    case 'warning':
    case 'unavailable':
      return 'warn'
    case 'critical':
    case 'exhausted':
      return 'bad'
  }
}

export function pressureBadgeLabel(level: DiskPressureLevel, hasData: boolean): string {
  if (!hasData) return '미보고'
  switch (level) {
    case 'ok':
      return '정상'
    case 'warning':
      return '주의'
    case 'critical':
      return '위험'
    case 'exhausted':
      return '공간 부족'
    case 'unavailable':
      return '조회 오류'
  }
}

const REASON_TEXT: Record<DiskStatusReason, string> = {
  low_disk_space: '여유 공간이 적음',
  critical_disk_space: '여유 공간이 매우 적음',
  disk_probe_unavailable: '디스크를 읽지 못함',
  storage_space_exhausted_enospc: '최근 공간 부족 오류(ENOSPC)',
}

/** A reason this build does not know reads as the server wrote it. */
export function diskReasonText(reason: SentCode<DiskStatusReason>): string {
  switch (reason.kind) {
    case 'known': return REASON_TEXT[reason.code]
    case 'unknown': return reason.raw
  }
}

/** The reasons as the server wrote them, for a tooltip. */
export function diskReasonCodes(reasons: readonly SentCode<DiskStatusReason>[]): string | undefined {
  const codes = reasons.map((reason) => {
    switch (reason.kind) {
      case 'known': return reason.code
      case 'unknown': return reason.raw
    }
  })
  return codes.length > 0 ? codes.join(' · ') : undefined
}

const PERCENT_MAX = 100

/** The level, the used share as a bar, and why. Nothing while the disk is
 *  fine or unread. */
export function DiskWarningLine(props: {
  readonly hostStorage: Record<string, unknown> | null
  readonly onOpen: () => void
}) {
  const decoded = useMemo(() => decodeDiskObservation(props.hostStorage), [props.hostStorage])
  if (decoded === null) return null
  const { level } = classifyDiskPressure(decoded)
  if (level === 'ok') return null
  const tone = pressureTone(level, true)
  const percent = decoded.filesystem?.capacityPercent ?? null
  const filled = percent === null ? null : Math.max(0, Math.min(PERCENT_MAX, percent))
  const words = [
    ...(percent !== null ? [`사용률 ${percent.toFixed(1)}%`] : []),
    ...decoded.statusReasons.map(diskReasonText),
  ]
  const title = [diskReasonCodes(decoded.statusReasons), decoded.filesystem?.error ?? undefined]
    .filter((part): part is string => part !== undefined)
    .join('\n')
  return html`
    <div className="sbx-disk-warning" role="alert" data-tone=${tone} data-testid="sandbox-disk-warning" title=${title || undefined}>
      <span className="hst-badge" data-tone=${tone}>디스크 ${pressureBadgeLabel(level, true)}</span>
      ${filled !== null && html`
        <div
          className="hst-bar-track sbx-disk-warning-bar"
          role="progressbar"
          aria-label="호스트 디스크 사용률"
          aria-valuemin=${0}
          aria-valuemax=${PERCENT_MAX}
          aria-valuenow=${Math.round(filled)}
        >
          <div className="hst-bar-fill" data-tone=${tone} style=${{ width: `${filled}%` }} />
        </div>
      `}
      ${words.length > 0 && html`<span className="tnum">${words.join(' · ')}</span>`}
      <button type="button" className="btn-ghost" onClick=${props.onOpen}>저장 공간 보기</button>
    </div>
  `
}
