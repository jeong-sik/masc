import { briefSchema, followKind, journalSchema } from './addon-workshop-contract'

export const scope = 'external_review_and_submit'
const bounded = { type: 'string', minLength: 1, maxLength: 200 }
export const fixed = (value: string) => ({ type: 'string', const: value })
const choices = (...values: string[]) => ({ type: 'string', enum: values })
export function closed(properties: Record<string, unknown>, required: string[]) {
  return { type: 'object', properties, required, additionalProperties: false }
}
export const brief = closed({
  schema: fixed(briefSchema), mode: choices('delegate', 'propose'), revision: bounded,
  reader: closed({ who: bounded, stuck: bounded, goal: bounded, want: bounded, presentation: { type: 'array', items: bounded } }, []),
  reference: bounded, note: bounded,
}, ['schema', 'revision', 'mode'])
export const schema = { type: 'object', oneOf: [
  closed({ kind: fixed('ask'), topic: { ...bounded, title: '그림 질문' }, confirm: choices('decline', scope), brief },
    ['kind', 'topic', 'confirm']),
  closed({ kind: fixed(followKind), run: bounded, expected_seq: { type: 'integer', minimum: 1 },
    operation: choices('resume', 'revise', 'stop', 'reopen', 'show_plans'), note: bounded, confirm: choices('decline', 'confirm_action', scope) },
  ['kind', 'run', 'expected_seq', 'operation', 'confirm']),
] }
export const revision = 'b'.repeat(64)
export const catalog = {
  schema: briefSchema, revision, limits: { who: 80, want: 200, note: 200 },
  goals: [{ id: 'flight', name: '날아가는 원리', question: '무엇이 달라질까?', check: '차이를 짚어 보기', example: '어디로 날아갈까?' }],
  templates: [{ id: 'bird', name: '비행', goal: 'flight', presentation: ['stages', 'basic'] }],
  ways: [{ id: 'stages', name: '단계별로 그리기' }], levels: { audience: [{ id: 'basic', name: '처음' }, { id: 'expert', name: '고급' }] },
}
export const options = { kind: 'value', lane_id: 'studio/catalog', fields: { catalog } }
export const instance = { instance_id: 'studio', incarnation: 'studio', run_id: 'host', addon_id: 'lab', title: '그림',
  runtime_presence: 'live', stopping: false, phase: { kind: 'attached' }, revision: 'rev', observation_seq: 5, rows_count: 2 }
export const coverage = [{ source_id: 'studio', incarnation: 'studio', complete: true }]
export const controls = { schema: 'masc.lane.workshop.controls.v1', sequence: 17, operations: ['revise'], note_limit: 200, in_conversation: false }
export const delivery = { service: 'enabled', page: true, gate: 'passed', review: 'passed', upload: 'not_submitted', publication: 'none' }
export const progress = { schema: 'masc.lane.workshop.v1', headline: '제작본 보관', detail: '질문 하나', kind: 'closed', step: 'result',
  controls, delivery, journal: { schema: journalSchema, sequence: controls.sequence } }
export const run = { kind: 'value', lane_id: 'studio/runs', subject_id: 'r1', observed_at: 50,
  fields: { run: 'r1', topic: '공기가 어떻게 움직일까?', dry: false, publication: 'not_submitted', workshop: progress } }
