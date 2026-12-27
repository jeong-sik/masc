import calendarProgram from './patchbay-google-calendar.gs?raw'
import { appsScriptPostOptions } from './patchbay-apps-script'

/** A new, private Apps Script project. Calendar is read through REST for its HTTP 410 response. */
export const calendarManifest = JSON.stringify({
  timeZone: 'Etc/UTC',
  runtimeVersion: 'V8',
  dependencies: {
    enabledAdvancedServices: [{ userSymbol: 'Calendar', serviceId: 'calendar', version: 'v3' }],
  },
  oauthScopes: [
    'https://www.googleapis.com/auth/calendar.events.readonly',
    'https://www.googleapis.com/auth/userinfo.email',
    'https://www.googleapis.com/auth/script.external_request',
    'https://www.googleapis.com/auth/script.scriptapp',
  ],
}, null, 2)

export function buildCalendarExample(endpoint: string, installationId: string, bindingId: string): string {
  return [
    `const MASC_URL = ${JSON.stringify(endpoint)};`,
    `const MASC_INSTALLATION = ${JSON.stringify(installationId)};`,
    `const MASC_BINDING = ${JSON.stringify(bindingId)};`,
    '', appsScriptPostOptions, '', calendarProgram,
  ].join('\n')
}
