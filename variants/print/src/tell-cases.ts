// Tells what came of a page in several cases: a line for each, under the name
// that it has in the picture.
import { type Cases, labelOf, type Met } from './cases.ts'
import { listed, marks } from './difference/say.ts'
import { allOf, TALLEST } from './eyes/look.ts'
import { sayBroken } from './fresh.ts'
import { silent, tellNothing } from './tell-states.ts'
import { changed, tellMute, tellUnchanged } from './tell-stress.ts'
import { MEASURED_TO } from './tell.ts'

const FEW_FLAWS = 3

export function tellCases(frame: string, at: string | undefined, { rest, met, picture }: Cases): string[] {
  const order = new Map(rest.nodes.map(({ mark }, i) => [mark, i])), are = (all: readonly string[], one: string, several: string) => `${marks(all, order)} ${all.length > 1 ? several : one}`
  const wrong = (all: readonly string[]): string[] =>
    all.length ? [...all.slice(0, FEW_FLAWS), ...(all.length > FEW_FLAWS ? [`and ${all.length - FEW_FLAWS} more`] : [])] : ['nothing goes wrong that was well at rest']

  const told = (one: Met): readonly string[] => {
    const whom = one.at ?? at
    if ('stress' in one) {
      const { stress, came } = one
      return 'done' in came ? [changed(came.done), ...wrong([...tellMute(came.done), ...sayBroken(came.broken), ...came.flaws.map(f => f.say)])] : [tellUnchanged(stress, frame, whom, came)]
    }
    const { state, came } = one
    if ('already' in came) return [`${are(came.already, 'is', 'are')} so at rest already`]
    if (!('on' in came)) return [tellNothing(state, frame, whom, came)]
    const { on, left, moves, same, mute, flaws, broken } = came
    return [
      ...(on.length === 1 && on[0]?.mark === whom ? [] : [`on ${marks(on.map(a => a.mark), order)}${on.length > 1 ? ' at once' : ''}`]),
      ...moves.map(name => `the animation "${name}" begins`),
      ...(!same ? [...(mute.length ? [are(mute, 'looks as at rest', 'look as at rest')] : []), ...wrong([...sayBroken(broken), ...flaws.map(f => f.say)])]
        : moves.length ? [] : new Set(on.map(a => silent(state, a)))),
      ...(left.length ? [`${marks(left, order)} can open too`] : []),
    ]
  }
  const isLong = [rest, ...met.flatMap(({ came }) => ('done' in came ? [came.now] : []))].some(seen => allOf(seen).height > TALLEST)
  const drawn = met.filter(({ came }) => 'on' in came || 'done' in came).map(labelOf)
  return [
    ...(picture ? [`${at ?? 'the whole page'} at ${frame}: ${listed(['at rest', ...drawn])}, beside each other at ${Math.round(picture.shown[0] * 100)}% of its size; a look at one of them alone tells more of it`] : []),
    ...met.map(one => `${labelOf(one)}: ${told(one).join('; ')}`),
    ...(isLong ? [`${MEASURED_TO}, and nothing below that is in a state here`] : []),
  ]
}
