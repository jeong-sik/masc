import { isRecord } from './type-guards'

/** A completed Tool_result carries data for the requested tool. Some
 * successful HTTP calls instead acknowledge work that is still pending. */
export function completedToolData(value: unknown, name: string): Record<string, unknown> | null {
  if (!isRecord(value) || value.ok !== true || value.error != null || value.error_code != null
    || ('success' in value && value.success !== true)) return null
  const result = value.result
  if (!isRecord(result) || result.tool_name !== name || result.disposition !== 'completed'
    || 'error' in result || 'failure_class' in result || 'effect_disposition' in result
    || !isRecord(result.data)) return null
  return result.data
}
