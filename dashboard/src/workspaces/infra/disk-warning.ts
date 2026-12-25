/** Host disk pressure in words. */

import type { SentCode } from '../../lib/wire-decode'
import type { DiskPressureLevel, DiskStatusReason } from '../../shell/shell-state'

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
