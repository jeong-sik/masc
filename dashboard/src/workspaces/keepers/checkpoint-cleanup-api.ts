import { apiMutate } from '../../core/transport'
import { isCount, isNonBlank, isRecord, isStringArray } from '../../lib/type-guards'

interface Target {
  readonly keeper: string
  readonly trace: string
}

function readReport(value: unknown) {
  if (!isRecord(value)
    || !isCount(value.messages_before) || !isCount(value.messages_after)
    || !isCount(value.bytes_before) || !isCount(value.bytes_after)
    || !isCount(value.reasoning_blocks_stripped) || !isCount(value.tool_results_cleared)
    || !isCount(value.messages_dropped_at_structural_break)
    || value.messages_before - value.messages_after !== value.messages_dropped_at_structural_break
    || value.bytes_before - value.bytes_after !== value.bytes_removed
  ) throw new Error('체크포인트의 정리 전후 수치가 맞지 않습니다.')
  return {
    before: value.messages_before,
    after: value.messages_after,
    bytesBefore: value.bytes_before,
    bytesAfter: value.bytes_after,
    reasoning: value.reasoning_blocks_stripped,
    tools: value.tool_results_cleared,
    dropped: value.messages_dropped_at_structural_break,
  }
}

function readOutcome(raw: unknown, target: Target, action: 'preview_purge' | 'apply_previewed_purge') {
  if (!isRecord(raw) || raw.schema !== 'masc.keeper_checkpoint_purge.v1'
    || raw.ok !== true || raw.action !== action
    || raw.keeper !== target.keeper || raw.trace_id !== target.trace
    || typeof raw.apply_allowed !== 'boolean' || !isCount(raw.history_count)
    || !isStringArray(raw.warnings)
  ) throw new Error('선택한 Keeper의 정리 결과를 확인하지 못했습니다.')
  return {
    raw, allowed: raw.apply_allowed, history: raw.history_count,
    report: readReport(raw.report), warnings: raw.warnings,
  }
}

interface Plan extends Target {
  readonly report: ReturnType<typeof readReport>
  readonly history: number
  readonly warnings: readonly string[]
}

export interface ReviewedCleanup extends Plan {
  readonly kind: 'ready'
  readonly previewId: string
}

export type CleanupPreview = ReviewedCleanup | (Plan & { readonly kind: 'registered' | 'unchanged' })

export interface CleanupReceipt extends Plan {
  readonly kind: 'applied'
  readonly backup: string
}

function checkpointPath(keeper: string) {
  return `/api/v1/keepers/${encodeURIComponent(keeper)}/checkpoints`
}

export function previewCheckpointCleanup(target: Target) {
  const action = 'preview_purge'
  return apiMutate<CleanupPreview>('POST', checkpointPath(target.keeper), { action }, {
    decode: (value) => {
      const { raw, allowed, history, report, warnings } = readOutcome(value, target, action)
      const plan = { ...target, report, history, warnings }
      if (raw.applied !== false || raw.backup_path !== null) {
        throw new Error('읽기 전용 미리보기 결과가 아닙니다.')
      }
      if (raw.preview_id === null) {
        if (!allowed) return { ...plan, kind: 'registered' }
        if (history === 0 && report.before === report.after && report.bytesBefore === report.bytesAfter
          && report.reasoning === 0 && report.tools === 0) return { ...plan, kind: 'unchanged' }
      }
      if (!allowed || typeof raw.preview_id !== 'string' || !/^[0-9a-f]{64}$/.test(raw.preview_id)) {
        throw new Error('정리할 범위를 확인하지 못했습니다. 미리보기를 다시 여세요.')
      }
      return { ...plan, kind: 'ready', previewId: raw.preview_id }
    },
  })
}

export function applyCheckpointCleanup(plan: ReviewedCleanup) {
  const action = 'apply_previewed_purge'
  return apiMutate<CleanupReceipt>('POST', checkpointPath(plan.keeper), { action, preview_id: plan.previewId }, {
    decode: (value) => {
      const { raw, allowed, history, report, warnings } = readOutcome(value, plan, action)
      const expected: Readonly<Record<string, number>> = plan.report
      if (!allowed || raw.applied !== true || raw.preview_id !== null || !isNonBlank(raw.backup_path)
        || history !== plan.history
        || Object.entries(report).some(([key, count]) => expected[key] !== count)
      ) throw new Error('미리 본 결과와 백업 경로를 확인하지 못했습니다.')
      return {
        kind: 'applied', keeper: plan.keeper, trace: plan.trace,
        history, report, warnings, backup: raw.backup_path,
      }
    },
  })
}
