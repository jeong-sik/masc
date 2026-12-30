### Fixed

- Native Keeper attempts use the generation transport's record of entry for
  replay decisions. Serializing the body or seeing an error that resembles
  a provider response cannot establish that a turn was sent.
- A remote input count is tracked separately. The provider can receive that
  call and decline generation on fit, without a generation attempt. Later
  input counts cannot erase an earlier generation in the same attempt.
- If a count stalls and the next provider has a stated wait, a chat can
  restart from its admitted input or keep the pending retry on the interrupted
  path. An interrupted walk waits the configured stall interval before a
  retry even when earlier failures change order. A handoff can proceed
  immediately on an untried path.
  A generation already sent retains its own recovery rules. Reviewers
  distinguish a failed preflight from a request that could return a verdict.
