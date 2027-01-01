// A tick ratio converts durations only. Counters from different clock
// domains cannot be subtracted, even when both advance in nanoseconds.
export function isHostClock(clock) {
  if (clock?.kind === 'linux-monotonic') return clock.numer === 1 && clock.denom === 1
  return clock?.kind === 'mach-host-time' && [clock.numer, clock.denom].every(value =>
    Number.isInteger(value) && value > 0 && value <= 0xffffffff)
}

export function sameHostTimebase(a, b) {
  return isHostClock(a) && isHostClock(b) && a.kind === b.kind
    && (a.numer === b.numer && a.denom === b.denom
      || BigInt(a.numer) * BigInt(b.denom) === BigInt(b.numer) * BigInt(a.denom))
}
