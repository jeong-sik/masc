// Standings for test fixtures. The server decides every standing; a fixture
// names the one its case needs.

import type { RuntimeStanding, StandingCause, StandingState } from './types'

/** A runtime or account no call has answered since the server started. */
export const UNVERIFIED: RuntimeStanding = { state: 'unverified', cause: null, until: null, until_by: null }

export function standingOf(
  state: StandingState,
  cause: StandingCause | null = null,
  until: number | null = null,
  untilBy: 'provider' | 'masc' | null = until === null ? null : 'provider',
): RuntimeStanding {
  return { state, cause, until, until_by: untilBy }
}
