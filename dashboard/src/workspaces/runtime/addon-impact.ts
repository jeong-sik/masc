import { expectNullableStringField, expectRequiredArrayField, expectRequiredStringField, expectWireRecord } from '../../lib/wire-decode'
import type { LaneAddonDeclaration } from './types'

export const IMPACT_KINDS = [
  'input', 'output', 'action', 'tool', 'patch_in', 'patch_out', 'patch',
  'consumer', 'screen', 'page', 'endpoint', 'external', 'storage', 'capability',
] as const
export const IMPACT_EFFECTS = ['provided', 'dependent', 'retained'] as const

export interface ImpactItem {
  readonly kind: typeof IMPACT_KINDS[number]
  readonly effect: typeof IMPACT_EFFECTS[number]
  readonly name: string
  readonly detail: string | null
}

export interface AddonImpact {
  readonly complete: boolean
  readonly items: readonly ImpactItem[]
}

const context = '플러그인 변경 내역'

export function decodeImpact(raw: unknown): AddonImpact {
  const record = expectWireRecord(raw, context)
  if (typeof record.complete !== 'boolean') throw new Error('변경 내역을 모두 읽었는지 확인할 수 없습니다.')
  const items = expectRequiredArrayField<unknown>(record, 'items', context).map((value, index): ImpactItem => {
    const label = `${context}[${index}]`
    const item = expectWireRecord(value, label)
    const kind = IMPACT_KINDS.find(key => key === item.kind)
    const effect = IMPACT_EFFECTS.find(key => key === item.effect)
    const name = expectRequiredStringField(item, 'name', label)
    if (!kind || !effect || !name.trim()) throw new Error(`${label} 항목을 해석할 수 없습니다.`)
    return { kind, effect, name, detail: expectNullableStringField(item, 'detail', label) }
  })
  return { complete: record.complete, items }
}

export interface ImpactTarget {
  readonly installation_id: string
  readonly source_revision: string
  readonly desired_revision: string
}

export function impactTarget(declaration: LaneAddonDeclaration): ImpactTarget | null {
  const { id, source_revision, desired_revision } = declaration
  if (!id || !source_revision || !desired_revision) return null
  return { installation_id: id, source_revision, desired_revision }
}

/** An installation can keep its name across edits and package replacements. */
export function decodeInstallationImpact(raw: unknown, target: ImpactTarget): AddonImpact {
  const read = expectWireRecord(raw, context)
  if (read.installation_id !== target.installation_id
    || read.source_revision !== target.source_revision
    || read.desired_revision !== target.desired_revision) {
    throw new Error('설치 정보가 목록과 다릅니다. 플러그인 목록을 새로고침하세요.')
  }
  return decodeImpact(raw)
}
