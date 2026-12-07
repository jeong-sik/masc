// Unified string formatting utilities.

/**
 * User-visible marker string for missing scalar data in panel rows.
 *
 * `'--'` is the dashboard's convention for "value not present" in metadata
 * tables (RuntimeMetaRow, ConfigRow, supervisor cohort summary, fleet
 * counts, etc.). Captured here so that a future glyph change — e.g.
 * an em-dash `'—'` for typography polish or a longer label for
 * accessibility — propagates without sweeping every `?? '--'` callsite
 * again. Keep this in sync with any user-visible documentation that
 * shows the literal.
 */
export const MISSING_DATA_DASH = '--'

/**
 * Korean user-visible label for "value not present / status unknown" —
 * the textual counterpart to `MISSING_DATA_DASH` for sites that need a
 * readable phrase instead of a glyph.
 *
 * Shared by the `format-time` duration guards, the `status-label`
 * unknown-status branch, the `unified-status` default phase label and the
 * `operator-actions` preview fallback. Captured here so an accessibility or
 * localisation change
 * (e.g. switching to `'알 수 없음'`, adding a screen-reader prefix)
 * propagates without sweeping every callsite again.
 */
export const UNKNOWN_STATUS_LABEL = '확인 필요'

/**
 * Coerce an `unknown` caught error (try/catch, Promise reject) to a
 * display-ready string. Returns `err.message` when `err` is an `Error`
 * instance, otherwise routes through `String(err)` — which preserves
 * `'null'` / `'undefined'` distinctions and stringifies primitives.
 *
 * Differs from `fleet-telemetry-utils.errorMessageOrUnknown`, which
 * collapses every non-Error to the literal `'unknown error'`. Keep
 * both — `errorToString` surfaces the raw form (right for toast
 * messages and console logs), while the other is appropriate when a
 * stable display label is needed.
 *
 * ~45 call sites currently inline this exact ternary across
 * `dashboard-observer`, `lib/async-state` (file-internal helper),
 * `api/mcp`, `components/runtime-config-panel`,
 * `components/runtime-inspector`, `components/runtime-waterfall`,
 * `components/goals/goal-tree`,
 * `components/ide/execute-output-drawer`,
 * `components/ide/interject-store`,
 * `components/keeper-shared`, `components/tool-monitor/tool-monitor-reactivity`,
 * `components/task-manage/task-manage-state`,
 * `components/telemetry-unified`,
 * `components/tool-executor/tool-executor-state`,
 * `components/tool-executor/tool-result-display`,
 * `components/tools/config-resolution-panel`,
 * `components/tools/prompt-registry-panel`,
 * `components/verification-requests-panel`, etc. Callsite migration is
 * staged separately (see follow-up PR).
 */
export function errorToString(err: unknown): string {
  return err instanceof Error ? err.message : String(err)
}
