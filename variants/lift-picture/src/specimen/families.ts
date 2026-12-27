// Many colours of which nothing is said: those that belong together share a
// row. Which do is told by their names, as they were written.
import type { Paint } from './facts.ts'

/** From this many on, a layer for each would be a list. */
const MANY = 12, FEWEST = 4

/** How many pieces two names begin with in common. */
function shared(one: string, other: string): number {
  const a = one.split(/[.-]/), b = other.split(/[.-]/), end = a.findIndex((piece, i) => piece !== b[i])
  return end < 0 ? a.length : end
}

/** Parts a run where two neighbours have less in common than either has with the one beyond, and joins what is left too small to its nearer side. */
function parted(run: readonly Paint[]): Paint[][] {
  const near = run.slice(1).map((p, i) => shared(run[i]?.name ?? '', p.name)), groups: Paint[][] = []
  run.forEach((paint, i) => {
    const here = near[i - 1] ?? 0, isEnd = i === 0 || here < Math.max(near[i - 2] ?? 0, near[i] ?? 0)
    if (isEnd) groups.push([paint]); else groups.at(-1)?.push(paint)
  })
  const whole: Paint[][] = []
  for (const group of groups) { const last = whole.at(-1); if (last && last.length < FEWEST) last.push(...group); else whole.push(group) }
  const [end, before] = [whole.at(-1), whole.at(-2)]
  return end && before && end.length < FEWEST ? [...whole.slice(0, -2), [...before, ...end]] : whole
}

/** Colours that lie across the sheet by themselves, and rows of those that do not. */
export function layersIn(areas: readonly Paint[], isSaid: (paint: Paint) => boolean): Paint[][] {
  if (areas.length <= MANY) return areas.map(paint => [paint])
  const runs: { readonly alone: boolean; readonly of: Paint[] }[] = []
  for (const paint of areas) {
    const alone = isSaid(paint), last = runs.at(-1)
    if (!alone && last && !last.alone) last.of.push(paint); else runs.push({ alone, of: [paint] })
  }
  return runs.flatMap(({ of }) => parted(of))
}

/** So many things in lines of so many at most, each as full as the others. */
export function lined(count: number, most: number): number[] {
  const lines = Math.ceil(count / most)
  return Array.from({ length: lines }, (_, i) => Math.floor(count / lines) + (i < count % lines ? 1 : 0))
}
