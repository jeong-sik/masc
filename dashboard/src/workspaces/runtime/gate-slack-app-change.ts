import type { ApiError } from '../../core/transport'
import { isRecord, isStringArray } from '../../lib/type-guards'

export const SLACK_APPS_PATH = '/api/v1/gate/connector/slack/apps'

type Change = 'saved' | 'removed' | 'file_absent' | 'orphan_removed'

/** An ordinary connector snapshot can look the same before and after a
 * rotation. The receipt names the affected Keeper and operation. Check
 * that the returned snapshot is consistent with it. Another Keeper can
 * keep the connector online or report an error of its own. */
export function readSlackAppChange(keeper: string) {
  return (raw: unknown, status: number): Change | null => {
    if (status !== 200 || !isRecord(raw) || raw.channel !== 'slack' || raw.ok === false
      || !isRecord(raw.slack_app_change) || !isRecord(raw.slack_apps)) return null
    const receipt = raw.slack_app_change
    if (receipt.keeper_name !== keeper || Object.keys(receipt).length !== 2) return null
    const { apps, stray_files: strayFiles } = raw.slack_apps
    if (!Array.isArray(apps) || !isStringArray(strayFiles) || strayFiles.includes(keeper + '.toml')) return null
    const names = new Set<string>()
    for (const app of apps) {
      if (!isRecord(app) || typeof app.keeper_name !== 'string' || !app.keeper_name.trim()
        || app.keeper_name !== app.keeper_name.trim() || names.has(app.keeper_name)) return null
      names.add(app.keeper_name)
    }
    switch (receipt.result) {
      case 'saved': return names.has(keeper) ? receipt.result : null
      case 'removed':
      case 'file_absent':
      case 'orphan_removed': return names.has(keeper) ? null : receipt.result
      default: return null
    }
  }
}

/** The app file can already be in place when a reload fails. */
export function changeUncertain(error: ApiError): boolean {
  const status = error.status
  return status === null || status < 400 || status === 408 || status >= 500
}
