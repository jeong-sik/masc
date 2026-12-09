// Checking a model of a connected account. The server calls the model once
// through the account, with one tool to call, and records a Runtime of the
// person when the model answered and called it
// (lib/server/server_setup_account_login.ml, `verify`). A Keeper of the
// person runs only on such a Runtime. Account → 제공자 계정 sends the check
// (provider-accounts-tab.ts) and reads its answer here.

import { isRecord } from '../../lib/type-guards'

export const checkPath = '/api/v1/setup/accounts/verify'

/** How long the page waits for the answer of a check: the server gives the
    call of a model two minutes (`verification_timeout_s`), and the start and
    stop of the client come around them. A check with no answer by then is
    one whose end the page does not know. */
export const checkDeadlineMs = 150_000

/** The codes of a call that could not be made (status `unavailable`) and of
    a call that was made and did not pass (status `failed`), as
    lib/runtime/runtime_verification.ml gives them (`failure_code`,
    `status_of_failure`). */
const unavailableCodes = [
  'missing_credential', 'invalid_credential', 'unsupported_runtime', 'tools_not_declared',
  'invalid_configuration', 'client_not_authenticated', 'client_not_started', 'account_not_authorized',
] as const
const failedCodes = [
  'rate_limited', 'quota_exhausted', 'provider_overloaded', 'provider_auth_refused', 'key_refused',
  'provider_unreachable', 'model_not_found', 'provider_rejected', 'timed_out',
  'tool_not_called', 'tool_result_not_consumed', 'empty_response', 'model_unreported',
] as const

/** Why the call of a model did not pass. A code this page does not know is
    kept apart. */
export type CheckFailure = typeof unavailableCodes[number] | typeof failedCodes[number] | 'unrecognised'

/** What the server's call of a model found. */
export type Checked =
  /** The model answered and called the tool, and the person has a Runtime
      of it. `made` when this check made the Runtime; a Runtime of the same
      model made before is kept. */
  | { readonly kind: 'passed'; readonly made: boolean }
  /** `reason` is the server's own sentence. */
  | { readonly kind: 'failed'; readonly failure: CheckFailure; readonly reason: string | null }

const schema = 'masc.runtime_verification.v1'

/** The failure of `code` under `status`, or null when the server gives
    that code under the other status. */
function failureOf(status: 'failed' | 'unavailable', code: string): CheckFailure | null {
  const unavailable = unavailableCodes.find((known) => known === code)
  if (unavailable !== undefined) return status === 'unavailable' ? unavailable : null
  const failed = failedCodes.find((known) => known === code)
  if (failed !== undefined) return status === 'failed' ? failed : null
  return 'unrecognised'
}

/** The answer of a check: a passed call comes with its Runtime and no
    failure, and a failed one with a failure and no Runtime
    (`Runtime_verification.status_of_failure`). */
export function readChecked(json: unknown): Checked | null {
  if (!isRecord(json) || !isRecord(json.verification)) return null
  const { verification, runtime } = json
  if (verification.schema !== schema) return null
  const failure = verification.failure
  switch (verification.status) {
    case 'verified': {
      if (failure !== null || !isRecord(runtime) || typeof runtime.runtime_id !== 'string' || runtime.runtime_id === '') return null
      if (runtime.record !== 'made' && runtime.record !== 'existing') return null
      return { kind: 'passed', made: runtime.record === 'made' }
    }
    case 'failed':
    case 'unavailable': {
      if (runtime !== null || !isRecord(failure) || typeof failure.code !== 'string') return null
      const known = failureOf(verification.status, failure.code)
      if (known === null) return null
      const reason = typeof failure.message === 'string' && failure.message !== '' ? failure.message : null
      return { kind: 'failed', failure: known, reason }
    }
    default:
      return null
  }
}
