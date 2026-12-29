/** A personal selection for pictures. Only identifiers and choices go into browser storage. */
import { signal } from '@preact/signals-react'
import { isNonBlank, isRecord, isStringArray } from '../../../lib/type-guards'

export type FlowChoice = 'hide' | 'only'

interface Choice {
  readonly mode: FlowChoice
  readonly ids: readonly string[]
}

export interface LookFilters {
  readonly flows: Choice
  readonly goals: Choice
  readonly keepers: readonly string[]
  readonly groups: readonly string[]
  readonly working: boolean
  readonly hideQuiet: boolean
}

export const ALL_VISIBLE: LookFilters = {
  flows: { mode: 'hide', ids: [] },
  goals: { mode: 'hide', ids: [] },
  keepers: [], groups: [], working: false, hideQuiet: false,
}

export function filterCount(f: LookFilters): number {
  return f.flows.ids.length + f.goals.ids.length + f.keepers.length + f.groups.length + Number(f.working) + Number(f.hideQuiet)
}

interface Selection {
  readonly filters: LookFilters
  readonly warning: string | null
}

const ids = (value: unknown): value is readonly string[] =>
  isStringArray(value) && value.every(isNonBlank) && new Set(value).size === value.length

function choice(value: unknown): Choice | null {
  if (!isRecord(value) || (value.mode !== 'hide' && value.mode !== 'only') || !ids(value.ids)) return null
  return { mode: value.mode, ids: value.ids }
}

function decode(value: unknown): LookFilters | null {
  if (!isRecord(value)) return null
  const flows = choice(value.flows), goals = choice(value.goals)
  const { keepers, groups, working, hideQuiet } = value
  if (flows === null || goals === null || !ids(keepers) || !ids(groups)
    || typeof working !== 'boolean' || typeof hideQuiet !== 'boolean') return null
  return { flows, goals, keepers, groups, working, hideQuiet }
}

function stored(key: string): Selection {
  try {
    const raw = window.localStorage.getItem(key)
    if (raw === null) return { filters: ALL_VISIBLE, warning: null }
    const filters = decode(JSON.parse(raw))
    if (filters !== null) return { filters, warning: null }
  } catch {
    // A damaged record or a browser denying storage must leave the picture usable.
  }
  return { filters: ALL_VISIBLE, warning: '저장된 필터를 읽지 못해 전체를 표시합니다.' }
}

export function pictureFilters(workspace: string, account: string) {
  const key = 'dashboard:lanes-filters:v1:' + JSON.stringify([workspace, account])
  const state = signal(stored(key))
  const change = (filters: LookFilters) => {
    let warning = null
    try {
      if (filterCount(filters) === 0) window.localStorage.removeItem(key)
      else window.localStorage.setItem(key, JSON.stringify(filters))
    } catch {
      warning = '필터를 저장하지 못했습니다. 지금 화면에만 적용됩니다.'
    }
    state.value = { filters, warning }
  }
  const chooseFlow = (id: string, mode: FlowChoice) => {
    const filters = state.peek().filters
    const { flows } = filters
    const rest = flows.ids.filter(other => other !== id)
    // Inside a selection, hiding one leaves the others selected.
    if (mode === 'only') change({ ...filters, flows: { mode, ids: [id] } })
    else if (flows.mode === 'only' && rest.length > 0) change({ ...filters, flows: { mode: 'only', ids: rest } })
    else change({ ...filters, flows: { mode, ids: flows.mode === 'hide' ? [...rest, id] : [id] } })
  }
  return { state, change, chooseFlow }
}
export type PictureFilters = ReturnType<typeof pictureFilters>
