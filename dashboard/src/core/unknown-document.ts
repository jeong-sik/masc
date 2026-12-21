/**
 * RFC the-registry-knows-who-reads-each-field §3.5: the server answers
 * `UNKNOWN_DOCUMENT` to a document id its bundle does not hold, as when it
 * was installed with changed documents after this tab loaded. The tab then
 * reads the bundle again, once. A tab that reloaded from one bundle hash and
 * gets the answer again under the same hash shows the error instead: that
 * reload brought nothing the server knows, and another would loop.
 */

import { isRecord } from '../lib/type-guards'

const UNKNOWN_DOCUMENT_CODE = 'UNKNOWN_DOCUMENT'
const RELOADED_FROM_KEY = 'masc.dashboard.reloadedForUnknownDocument'

export function isUnknownDocumentAnswer(body: unknown): boolean {
  return isRecord(body) && Array.isArray(body.errors) && body.errors.some(error =>
    isRecord(error) && isRecord(error.extensions) && error.extensions.code === UNKNOWN_DOCUMENT_CODE)
}

export type UnknownDocumentStep = 'reload' | 'show'

/** `bundleHash` null: the tab sends texts, so no id of it can be unknown. */
export function unknownDocumentStep(
  bundleHash: string | null,
  storage: Pick<Storage, 'getItem' | 'setItem'>,
): UnknownDocumentStep {
  if (bundleHash === null || storage.getItem(RELOADED_FROM_KEY) === bundleHash) return 'show'
  storage.setItem(RELOADED_FROM_KEY, bundleHash)
  return 'reload'
}

export function reloadOnceForUnknownDocument(): void {
  let step: UnknownDocumentStep
  try {
    step = unknownDocumentStep(__MASC_DASHBOARD_BUNDLE_HASH__, window.sessionStorage)
  } catch {
    // Without the tab's storage nothing marks a reload as done, so a reload
    // could repeat: the error shows instead.
    step = 'show'
  }
  if (step === 'reload') window.location.reload()
}
