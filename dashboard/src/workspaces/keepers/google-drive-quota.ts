/** How full the Google Drive of each connected account is, under the service in a Keeper's settings. */

import { useEffect, useState } from 'react'
import { RefreshButton } from '../../components/primitives/refresh-button'
import { DEFAULT_GET_TIMEOUT_MS } from '../../config/constants'
import { currentSessionEpoch, isEpochCurrent } from '../../core/auth'
import { apiGet } from '../../core/transport'
import { html } from '../../lib/html'
import { DEFAULT_ACCOUNT } from '../../lib/oauth-account'
import { isRecord } from '../../lib/type-guards'
import { formatVolumeBytes } from '../shared-storage'
import type { KeeperAttachedAccount } from './types'

const WARN_PERCENT = 80
const BAD_PERCENT = 90

export type GoogleDriveQuota =
  | {
    readonly kind: 'ok'
    readonly usageBytes: number
    /** Null when the plan has no limit. */
    readonly limitBytes: number | null
    readonly trashBytes: number | null
    readonly email: string | null
  }
  | { readonly kind: 'not_attached' }
  | { readonly kind: 'error'; readonly reason: string }

function text(value: unknown): string | null {
  return typeof value === 'string' && value.trim().length > 0 ? value.trim() : null
}

/** Google counts bytes in decimal strings. */
function byteCount(raw: unknown): number | null {
  const value = typeof raw === 'string' && /^\d+$/.test(raw.trim()) ? Number(raw) : raw
  return typeof value === 'number' && Number.isSafeInteger(value) && value >= 0 ? value : null
}

export function decodeGoogleDriveQuota(raw: unknown): GoogleDriveQuota {
  if (!isRecord(raw)) return { kind: 'error', reason: '응답을 해석하지 못했습니다.' }
  switch (raw.status) {
    case 'not_attached': return { kind: 'not_attached' }
    case 'error': return { kind: 'error', reason: text(raw.reason) ?? '서버가 이유를 알리지 않았습니다.' }
    case 'ok': {
      const usageBytes = byteCount(raw.usage_bytes)
      const limitBytes = raw.unlimited === true ? null : byteCount(raw.limit_bytes)
      if (usageBytes === null || typeof raw.unlimited !== 'boolean' || (!raw.unlimited && limitBytes === null)) {
        return { kind: 'error', reason: '응답을 해석하지 못했습니다.' }
      }
      return { kind: 'ok', usageBytes, limitBytes, trashBytes: byteCount(raw.usage_in_trash_bytes), email: text(raw.email) }
    }
    default: return { kind: 'error', reason: '응답을 해석하지 못했습니다.' }
  }
}

function QuotaLine({ label, quota, onRetry }: {
  readonly label: string | null
  readonly quota: GoogleDriveQuota
  readonly onRetry: () => void
}) {
  if (quota.kind === 'not_attached') return null
  const name = label !== null && html`<strong>${label}</strong> `
  if (quota.kind === 'error') {
    return html`
      <li className="ap-service-note">
        ${name}용량을 읽지 못했습니다 · ${quota.reason}
        <${RefreshButton} targetLabel=${`${label ?? 'Google Drive'} 용량`} label="다시 시도" onRefresh=${onRetry} />
      </li>
    `
  }
  const { usageBytes, limitBytes, trashBytes, email } = quota
  const percent = limitBytes === null ? null : usageBytes === 0 ? 0 : limitBytes === 0 ? 100 : (usageBytes / limitBytes) * 100
  return html`
    <li className="ap-service-note">
      ${name}용량 ${formatVolumeBytes(usageBytes)}
      ${percent === null || limitBytes === null
        ? ' 사용 · 한도 없음'
        : html` / ${formatVolumeBytes(limitBytes)}
          <span className="kp-drive-quota-percent tnum"
            data-tone=${percent >= BAD_PERCENT ? 'bad' : percent >= WARN_PERCENT ? 'warn' : undefined}> ${percent.toFixed(1)}%</span>
          ${percent >= WARN_PERCENT && trashBytes !== null && trashBytes > 0 && ` · 휴지통을 비우면 ${formatVolumeBytes(trashBytes)} 줄어듭니다`}`}
      ${email !== null && ` · ${email}`}
    </li>
  `
}

/** Reads again whenever the Keeper's connections are read: [accounts] is a new list each time. */
export function GoogleDriveQuotaLines({ keeper, accounts }: {
  readonly keeper: string
  readonly accounts: readonly KeeperAttachedAccount[]
}) {
  const [quotas, setQuotas] = useState<Readonly<Record<string, GoogleDriveQuota>>>({})
  const [tries, setTries] = useState(0)
  useEffect(() => {
    const controller = new AbortController()
    const epoch = currentSessionEpoch()
    // Each account answers on its own: a slow one does not hold back the others.
    const read = async (account: string) => {
      const query = new URLSearchParams({ keeper })
      if (account !== DEFAULT_ACCOUNT) query.set('account', account)
      const answer = await apiGet<unknown>(`/api/v1/keepers/oauth/google-drive-quota?${query.toString()}`, {
        signal: controller.signal,
        timeoutMs: DEFAULT_GET_TIMEOUT_MS,
      })
      if (controller.signal.aborted || !isEpochCurrent(epoch)) return
      const quota = answer.ok ? decodeGoogleDriveQuota(answer.value) : { kind: 'error' as const, reason: answer.error.message }
      setQuotas(current => ({ ...current, [account]: quota }))
    }
    const held = accounts.flatMap(entry => entry.kind === 'held' ? [entry.account] : [])
    // An account that went away takes its numbers with it: its name can come back as another Google user.
    setQuotas(current => Object.fromEntries(Object.entries(current).filter(([account]) => held.includes(account))))
    for (const account of held) void read(account)
    return () => controller.abort()
  }, [keeper, accounts, tries])
  const shown = accounts.flatMap(({ kind, account }) => {
    const quota = quotas[account]
    return kind === 'held' && quota !== undefined ? [{ account, quota }] : []
  })
  if (shown.length === 0) return null
  return html`
    <ul className="kp-drive-quota" aria-label="Google Drive 용량">
      ${shown.map(({ account, quota }) => html`
        <${QuotaLine} key=${account} label=${accounts.length > 1 ? account : null} quota=${quota}
          onRetry=${() => setTries(tries + 1)} />
      `)}
    </ul>
  `
}
