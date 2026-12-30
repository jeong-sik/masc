### Fixed

- Keeper execution receipts keep the assembled prompt size and the bytes
  observed at the local handoff separate. A missing handoff has no byte
  count. A retry needs evidence of an actual request or a client send.
- When a run pauses for input or rolls over, its receipt records that stop
  even if the answer callback was absent. An empty execution capture on its
  own leaves the runtime outcome unknown.
