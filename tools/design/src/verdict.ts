// Whether a promise is kept, for the command line. Inside masc the add-on
// decides this, with code that is extracted from a proof.
import { type Held, inSteps, type Reading } from './promises.ts'

export type Verdict =
  | { readonly kind: 'kept' }
  | { readonly kind: 'broken'; readonly worst: Reading }
  | { readonly kind: 'unmeasured' }

export function verdictOf({ promise, readings }: Held): Verdict {
  const low = inSteps(promise, promise.low), high = inSteps(promise, promise.high)
  const past = ({ steps }: Reading) => Math.max(low - steps, steps - high, 0)
  const [worst] = readings.toSorted((a, b) => past(b) - past(a))
  return !worst ? { kind: 'unmeasured' } : past(worst) > 0 ? { kind: 'broken', worst } : { kind: 'kept' }
}
