import type { LaneAddonConfiguration } from '../runtime/types'

/**
 * Rows asked for one Lane Add-on installation. With an installation the server
 * reads yesterday's and today's daily log files instead of the live ring, so a
 * worker's rare rows still come back after the timeline has moved past them or
 * the server has restarted.
 */
export const INSTALLATION_LOGS_LIMIT = 200

/** The installation the box names: the text without the spaces around it, or
 *  null for a blank box, which asks for nothing. */
export function trimmedInstallation(raw: string): string | null {
  const installation = raw.trim()
  return installation === '' ? null : installation
}

/** The installation ids the declarations name, sorted and without repeats: the
 *  box matches a whole id, so it offers these instead of free guesses. */
export function installationIdsOf(configuration: LaneAddonConfiguration | null): string[] {
  if (configuration === null) return []
  return [...new Set(configuration.declarations.map((declaration) => declaration.id))].sort()
}
