/** How each Keeper's tool calls are approved. */

import { graphql } from 'relay-runtime'
import type {
  KeeperToolApprovalModesQuery,
  KeeperToolApprovalModesQuery$data,
} from '../../__generated__/KeeperToolApprovalModesQuery.graphql'
import { err, ok, type Result } from '../../lib/result'
import { authSession, canAccessMemberWorkspace } from '../../core/auth'
import { fetchRelayQuery } from '../../core/relay-environment'
import { decodeFailed } from '../../core/transport'
import { followReads } from '../../core/observer-notice'
import { type FetchReason, type Observed, observedAbsent, resourceCache } from '../../core/resource-cache'
import type { KeeperToolApprovalMode, KeeperToolApprovalModesData } from './types'
import { asNonEmptyString } from '../../lib/json-coerce'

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
