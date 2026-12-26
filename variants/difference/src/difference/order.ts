// Which of some things were moved, when they stand in another order now.

/**
 * Those that have to move so that the others can stay in their order: as little
 * as can be, by what each weighs. `places` says where each one stood before.
 */
export function moved(places: readonly number[], weights: readonly number[]): Set<number> {
  const best: number[] = [], back: number[] = []
  places.forEach((place, i) => {
    let longest = -1
    for (let j = 0; j < i; j++) if (places[j]! < place && (longest < 0 || best[j]! > best[longest]!)) longest = j
    best[i] = weights[i]! + (longest < 0 ? 0 : best[longest]!)
    back[i] = longest
  })
  const all = new Set(places.keys())
  for (let i = best.indexOf(Math.max(...best)); i >= 0; i = back[i]!) all.delete(i)
  return all
}
