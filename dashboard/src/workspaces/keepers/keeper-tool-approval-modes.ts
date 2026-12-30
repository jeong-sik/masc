/** Whether each Keeper asks in its chat before it uses a tool. */

import { graphql } from 'relay-runtime'
import type {
  KeeperToolApprovalModesQuery,
  KeeperToolApprovalModesQuery$data,
} from '../../__generated__/KeeperToolApprovalModesQuery.graphql'
import { err, ok, type Result } from '../../lib/result'
import { authSession, canAccessMemberWorkspace, currentSessionEpoch, isEpochCurrent } from '../../core/auth'
import { fetchRelayQuery } from '../../core/relay-environment'
import { type ApiError, apiMutate, decodeFailed } from '../../core/transport'
import { followReads } from '../../core/observer-notice'
import { type FetchReason, type Observed, observedAbsent, resourceCache } from '../../core/resource-cache'
import type { KeeperToolApprovalMode, KeeperToolApprovalModesData } from './types'
import { asNonEmptyString } from '../../lib/json-coerce'
import { isRecord } from '../../lib/type-guards'
import { failureOutcome } from '../runtime/write-outcome'

const keeperToolApprovalModesQuery = graphql`
  query KeeperToolApprovalModesQuery {
    keeperToolApprovalModes {
      defaultMode
      overrides {
        keeper
        mode
      }
      restoreError
    }
  }
`

type RelayToolApprovalMode = KeeperToolApprovalModesQuery$data['keeperToolApprovalModes']['defaultMode']

function mapToolApprovalMode(mode: RelayToolApprovalMode): KeeperToolApprovalMode | null {
  switch (mode) {
    case 'AUTO':
      return 'auto'
    case 'YOLO':
      return 'yolo'
    default: {
      const _: '%future added value' = mode
      void _
      return null
    }
  }
}

export function decodeToolApprovalModes(
  raw: KeeperToolApprovalModesQuery$data['keeperToolApprovalModes'],
): Result<KeeperToolApprovalModesData, string> {
  if (raw == null || typeof raw !== 'object' || !Array.isArray(raw.overrides)) {
    return err('도구 승인 모드 응답에 overrides 목록이 없습니다.')
  }
  const defaultMode = mapToolApprovalMode(raw.defaultMode)
  if (defaultMode === null) {
    return err(`알 수 없는 기본 도구 승인 모드입니다: ${String(raw.defaultMode)}`)
  }
  const overrides: Record<string, KeeperToolApprovalMode> = {}
  for (const row of raw.overrides) {
    if (row == null || typeof row !== 'object') return err('도구 승인 모드 override 항목이 객체가 아닙니다.')
    const k = asNonEmptyString(row.keeper)
    const m = mapToolApprovalMode(row.mode)
    if (!k || m === null) {
      return err(`유효하지 않은 도구 승인 모드 override 항목입니다: ${String(row.keeper)}`)
    }
    overrides[k] = m
  }
  return ok({
    defaultMode,
    overrides,
    restoreError: asNonEmptyString(raw.restoreError),
  })
}

export const TOOL_APPROVAL_MODES_KEY = 'keepers:tool-approval-modes'

export async function loadKeeperToolApprovalModes(
  reason: FetchReason = 'mount',
): Promise<Observed<KeeperToolApprovalModesData>> {
  if (!canAccessMemberWorkspace(authSession.peek())) {
    return observedAbsent('signed_out')
  }
  return resourceCache.fetch<KeeperToolApprovalModesData>(
    TOOL_APPROVAL_MODES_KEY,
    async (signal) => {
      const res = await fetchRelayQuery<KeeperToolApprovalModesQuery>(
        keeperToolApprovalModesQuery,
        {},
        { signal },
      )
      if (!res.ok) return res
      const decoded = decodeToolApprovalModes(res.value.keeperToolApprovalModes)
      return decoded.ok ? decoded : err(decodeFailed(decoded.error))
    },
    {
      ttlMs: 15_000,
      // A shown header follows the `tool_approval_mode` notice
      // (followKeeperToolApprovalModes). The Keeper's own event marks this
      // copy old while no header is shown.
      topics: ['keeper_tool_approval_mode_changed'],
      reason,
    },
  )
}

/** Reads the approval modes again on each `tool_approval_mode` notice and
 *  when the stream may be behind, until the returned stop is called. */
export function followKeeperToolApprovalModes(): () => void {
  return followReads(['tool_approval_modes'], () => {
    resourceCache.invalidateKey(TOOL_APPROVAL_MODES_KEY)
    void loadKeeperToolApprovalModes('sse')
  })
}

/** What the two choices are called on every screen. */
export const APPROVAL_WORDS = { auto: '규칙에 따라 묻기', yolo: '묻지 않음 (YOLO)' } as const satisfies Record<KeeperToolApprovalMode, string>

/** The choice of one Keeper, as read last. Null until it is read. */
export function toolApprovalModeOf(keeper: string): KeeperToolApprovalMode | null {
  const modes = resourceCache.observe<KeeperToolApprovalModesData>(TOOL_APPROVAL_MODES_KEY).value
  return modes.kind === 'value' ? modes.data.overrides[keeper] ?? modes.data.defaultMode : null
}

/** Successful responses name the Keeper and mode. audit_error is present
 * only when the mode was applied and its audit entry could not be saved. */
function readModeChange(raw: unknown, keeper: string, mode: KeeperToolApprovalMode) {
  if (!isRecord(raw) || raw.keeper !== keeper || raw.mode !== mode
    || ('ok' in raw && raw.ok !== true) || ('success' in raw && raw.success !== true)
    || 'error' in raw || 'error_code' in raw) {
    throw new Error('승인 모드 변경 응답에서 요청한 Keeper와 모드를 확인할 수 없습니다.')
  }
  if (!('audit_error' in raw)) return { unlogged: null }
  const detail = asNonEmptyString(raw.audit_error)
  if (!detail) throw new Error('승인 모드 변경의 감사 기록 상태를 읽을 수 없습니다.')
  return { unlogged: detail }
}

/** Saves the choice and reads it back. The answer says why the change is not in the audit log, when it is not. */
export async function setKeeperToolApprovalMode(
  keeper: string,
  mode: KeeperToolApprovalMode,
): Promise<Result<{ readonly unlogged: string | null }, ApiError>> {
  const epoch = currentSessionEpoch()
  const saved = await apiMutate<{ readonly unlogged: string | null }>(
    'POST',
    '/api/v1/keepers/tool-approval-mode',
    { name: keeper, mode },
    { decode: raw => readModeChange(raw, keeper, mode) },
  )
  if (isEpochCurrent(epoch) && (saved.ok || failureOutcome(saved.error.kind) !== 'refused')) {
    resourceCache.invalidateKey(TOOL_APPROVAL_MODES_KEY)
    await loadKeeperToolApprovalModes('manual')
  }
  return saved
}
