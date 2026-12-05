/**
 * The logs route for one Lane Add-on installation. With `installation` the
 * server reads yesterday's and today's daily log files instead of the live
 * ring, so a worker's rare rows still come back after the timeline has moved
 * past them or the server has restarted.
 */
export const INSTALLATION_LOGS_LIMIT = 200

export function installationLogsPath(installation: string, limit = INSTALLATION_LOGS_LIMIT): string {
  return `/api/v1/dashboard/logs?limit=${limit}&installation=${encodeURIComponent(installation.trim())}`
}
