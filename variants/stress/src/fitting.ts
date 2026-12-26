// How much can be said in one answer to a Keeper.

/** In bytes. An answer holds 12,000, and the add-on has words of its own in it. */
const ROOM = 10_000

/** The first of these lines, as many as find room beside those that have to be there. */
export function fitting(lines: readonly string[], beside: readonly string[]): readonly string[] {
  let room = ROOM - Buffer.byteLength(beside.join('\n'))
  const over = lines.findIndex(line => { room -= Buffer.byteLength(line) + 1; return room < 0 })
  return over < 0 ? lines : lines.slice(0, over)
}
