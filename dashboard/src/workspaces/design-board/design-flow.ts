/** The same private record crosses the worker boundary and a JSON file.
 * File contents are data only. A target is never a user-supplied selector. */
import { Schema } from '../../lib/wire-schema'

const natural = Schema.NonNegativeInt.pipe(Schema.filter<number>(Number.isSafeInteger))
const positive = natural.pipe(Schema.positive())
const words = Schema.NonEmptyString.pipe(Schema.filter<string>(v => v.trim().length > 0))
const name = words.pipe(Schema.filter<string>(v => v.trim() === v))
export const FLOW_FORMAT = 'masc.design-flow/v1'

const Target = Schema.Union(
  Schema.Struct({ kind: Schema.Literal('id'), id: words }),
  Schema.Struct({
    kind: Schema.Literal('control'), index: natural, page: Schema.String.pipe(Schema.pattern(/^[0-9a-f]{64}$/)),
  }),
)
const Common = { target: Target, label: words, comment: Schema.optional(words) }
const Step = Schema.Union(
  Schema.Struct({ ...Common, kind: Schema.Literal('open', 'close', 'check', 'uncheck') }),
  Schema.Struct({
    ...Common, kind: Schema.Literal('go'), to: positive, motion: Schema.Literal('cut', 'fade', 'slide'),
  }),
)
const Flow = Schema.Struct({
  format: Schema.Literal(FLOW_FORMAT), design: words, draft: positive, frame: words, name,
  steps: Schema.NonEmptyArray(Step),
})
const Revision = Schema.Struct({ name, revision: positive })
const strict = { onExcessProperty: 'error' } as const
export const readFlowFile = Schema.decodeUnknownSync(Schema.Struct({ flow: Flow, revision: natural }), strict)
export const readFlowIndex = Schema.decodeUnknownSync(Schema.Struct({
  entries: Schema.Array(Revision), next_before: Schema.optional(positive),
}), strict)
export const readFlowSaved = Schema.decodeUnknownSync(Schema.Struct({ revision: positive }), strict)

export type FlowTarget = typeof Target.Type
export type FlowStep = typeof Step.Type
export type FlowBody = typeof Flow.Type
export type FlowFile = ReturnType<typeof readFlowFile>
export type FlowEntry = typeof Revision.Type
export type FlowMotion = Extract<FlowStep, { kind: 'go' }>['motion']
export type FlowPosition = { readonly draft: number; readonly since: number; readonly motion: FlowMotion }

/** Entering even the same draft again starts it from its initial HTML. */
export function positionAt(draft: number, steps: readonly FlowStep[], cursor: number): FlowPosition {
  for (let i = cursor - 1; i >= 0; i--) {
    const step = steps[i]
    if (step?.kind === 'go') return { draft: step.to, since: i + 1, motion: step.motion }
  }
  return { draft, since: 0, motion: 'cut' }
}

export function sameTarget(a: FlowTarget, b: FlowTarget): boolean {
  return a.kind === 'id'
    ? b.kind === 'id' && a.id === b.id
    : b.kind === 'control' && a.index === b.index && a.page === b.page
}

export function outcome(step: FlowStep): string {
  switch (step.kind) {
    case 'open': return '펼침'
    case 'close': return '접음'
    case 'check': return '선택'
    case 'uncheck': return '선택 해제'
    case 'go': return `시안 ${step.to}로 이동`
  }
}
