### Fixed

- When a delegation result returns after an interrupted turn, the asking
  Keeper can see which of its recent turns already received that operation
  from the same Keeper and how they ended. The current reply stays intact.
  A turn outcome alone cannot confirm the effects of a tool call.
