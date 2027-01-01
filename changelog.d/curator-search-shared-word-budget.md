### Changed

- The shared memory curator now gives the model the combined word, byte
  and result limits alongside the search fields. It asks for shorter phrases
  when the alternatives for a statement would exceed their allowance.
  The host continues to check every row before using a plan.
