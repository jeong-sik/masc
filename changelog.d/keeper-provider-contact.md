### Fixed

- Native Keeper attempts use the generation transport's record of entry for
  replay decisions. Serializing the body or seeing an error that resembles
  a provider response cannot establish that a turn was sent.
- A remote input count is tracked separately. The provider can receive that
  call and decline generation on fit, without a generation attempt. Later
  input counts cannot erase an earlier generation in the same attempt.
