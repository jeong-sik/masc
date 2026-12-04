/** Earliest first by the instant `sinceOf` reads from each item, so the one
 *  that has waited longest is the first row. An item with no instant comes
 *  after those, in the place it had: its wait is unknown, not short. */
export function earliestFirst<T>(items: readonly T[], sinceOf: (item: T) => number | null): T[] {
  const timed: { readonly item: T; readonly since: number }[] = []
  const untimed: T[] = []
  for (const item of items) {
    const since = sinceOf(item)
    if (since === null) untimed.push(item)
    else timed.push({ item, since })
  }
  // Array.prototype.sort is stable: two items with the same instant keep their order.
  timed.sort((a, b) => a.since - b.since)
  return [...timed.map((each) => each.item), ...untimed]
}
