import { goalMeasureText } from '../../api/goal-measure'
import { goalPhaseLabel, type GoalFormFields, type GoalItem, type GoalMeasure } from './types'

export type EditableGoal = Pick<GoalItem, 'id' | 'title' | 'procedure' | 'priority' | 'dueDate' | 'phase' | 'resumePhase'>
  & { readonly measure: GoalMeasure; readonly criterionRevision: string }

export function canEditGoal(goal: GoalItem): goal is GoalItem & EditableGoal {
  return goal.measure !== null && goal.criterionRevision !== null && goal.criterionRevision.trim() !== ''
}

export type GoalEditorTarget =
  | { kind: 'create'; id: string }
  | { kind: 'edit'; goal: EditableGoal }

export type Draft = Omit<GoalFormFields, 'priority'> & {
  priority: string
  dueDate: string
  // The selected measure can come from an earlier revision than the one
  // that guards the next write, even after more than one conflict.
  readonly measureSource: GoalMeasure | null
}

function measureFields(measure: GoalMeasure | null) {
  return {
    measureSource: measure,
    measureKind: measure?.kind ?? 'done_when',
    condition: measure?.kind === 'done_when' ? measure.condition : '',
    noun: measure?.kind === 'count' ? measure.noun : '',
    total: measure?.kind === 'count' ? String(measure.total) : '1',
    direction: measure?.kind === 'quantity' ? measure.direction : 'at_least',
    target: measure?.kind === 'quantity' ? String(measure.target) : '1',
    unit: measure?.kind === 'quantity' ? measure.unit : '',
  } as const
}

export function initialDraft(goal: EditableGoal | null): Draft {
  return {
    title: goal?.title ?? '',
    procedure: goal?.procedure ?? '',
    priority: String(goal?.priority ?? 2),
    dueDate: goal?.dueDate ?? '',
    ...measureFields(goal?.measure ?? null),
  }
}

export function sameMeasure(left: GoalMeasure, right: GoalMeasure): boolean {
  switch (left.kind) {
    case 'done_when': return right.kind === 'done_when' && left.condition === right.condition
    case 'count': return right.kind === 'count' && left.noun === right.noun && left.total === right.total
    case 'quantity': return right.kind === 'quantity' && left.unit === right.unit
      && left.direction === right.direction && left.target === right.target
  }
}

// A phase change can make an edit invalidate proof. Keep the values the
// person opened even if the list receives a fresh answer in the meantime.
export function expectedGoal(goal: EditableGoal) {
  return {
    criterion_revision: goal.criterionRevision,
    priority: goal.priority,
    due_date: goal.dueDate,
    phase: goal.phase.toLowerCase(),
    ...(goal.resumePhase === null ? {} : { resume_phase: goal.resumePhase.toLowerCase() }),
  }
}

function sameInputMeasure(a: Draft, b: Draft) {
  if (a.measureKind !== b.measureKind) return false
  switch (a.measureKind) {
    case 'done_when': return a.condition === b.condition
    case 'count': return a.noun === b.noun && a.total === b.total
    case 'quantity': return a.unit === b.unit && a.direction === b.direction && a.target === b.target
  }
}

function phaseText(goal: EditableGoal) {
  const phase = goalPhaseLabel(goal.phase)
  return goal.resumePhase ? `${phase} (재개 시 ${goalPhaseLabel(goal.resumePhase)})` : phase
}

// Merge from the last reviewed values, never from whichever row is selected
// now. A measure is a single typed value. Mixing its unit and another edit's
// target could produce a condition neither person wrote.
export function compareEdits(opened: EditableGoal, draft: Draft, current: EditableGoal) {
  const before = initialDraft(opened)
  const latest = initialDraft(current)
  const changes: { label: string; value: string; conflict: boolean }[] = []
  const mine = { ...draft }
  const theirs = { ...draft }
  const labels = { title: '제목', procedure: '측정 방법', priority: '우선순위', dueDate: '마감일' }
  for (const key of ['title', 'procedure', 'priority', 'dueDate'] as const) {
    if (before[key] === latest[key]) continue
    const conflict = draft[key] !== before[key] && draft[key] !== latest[key]
    changes.push({ label: labels[key], value: latest[key] || '없음', conflict })
    if (!conflict) mine[key] = latest[key]
    theirs[key] = latest[key]
  }
  if (!sameMeasure(opened.measure, current.measure)) {
    const conflict = !sameInputMeasure(before, draft) && !sameInputMeasure(latest, draft)
    changes.push({ label: '성공 조건', value: goalMeasureText(current.measure), conflict })
    const measure = measureFields(current.measure)
    if (!conflict) Object.assign(mine, measure)
    Object.assign(theirs, measure)
  }
  if (opened.phase !== current.phase || opened.resumePhase !== current.resumePhase) {
    changes.push({ label: '단계', value: phaseText(current), conflict: false })
  }
  if (changes.length === 0) {
    if (opened.criterionRevision === current.criterionRevision) return null
    changes.push({ label: '성공 조건', value: '같은 내용으로 다시 저장됨', conflict: false })
  }
  return { changes, mine, theirs, overlaps: changes.some(change => change.conflict) }
}
