import { array, boolean, nonEmpty, nullable, object, picklist, pipe, safeParse, string, type InferOutput } from 'valibot'
import type { LaneAddonDeclaration } from './types'

export const IMPACT_KINDS = [
  'input', 'output', 'action', 'tool', 'patch_in', 'patch_out', 'patch',
  'consumer', 'screen', 'endpoint', 'external', 'storage', 'capability',
] as const
export const IMPACT_EFFECTS = ['provided', 'dependent', 'retained'] as const

const identifier = pipe(string(), nonEmpty())
const impactSchema = object({
  complete: boolean(),
  items: array(object({
    kind: picklist(IMPACT_KINDS),
    effect: picklist(IMPACT_EFFECTS),
    name: identifier,
    detail: nullable(string()),
  })),
})

export type AddonImpact = InferOutput<typeof impactSchema>
export type ImpactItem = AddonImpact['items'][number]

export function decodeImpact(raw: unknown): AddonImpact {
  const result = safeParse(impactSchema, raw, { abortEarly: true })
  if (!result.success) throw new Error('플러그인의 변경 내역을 해석할 수 없습니다.')
  return result.output
}

const ownerSchema = object({
  installation_id: identifier,
  source_revision: identifier,
  desired_revision: identifier,
})
export type ImpactTarget = InferOutput<typeof ownerSchema>

export function impactTarget(declaration: LaneAddonDeclaration): ImpactTarget | null {
  const { id, source_revision, desired_revision } = declaration
  if (!id || !source_revision || !desired_revision) return null
  return { installation_id: id, source_revision, desired_revision }
}

/** An installation can keep its name across edits and package replacements. */
export function decodeInstallationImpact(raw: unknown, target: ImpactTarget): AddonImpact {
  const read = safeParse(ownerSchema, raw, { abortEarly: true })
  if (!read.success || read.output.installation_id !== target.installation_id
    || read.output.source_revision !== target.source_revision
    || read.output.desired_revision !== target.desired_revision) {
    throw new Error('설치 정보가 목록과 다릅니다. 플러그인 목록을 새로고침하세요.')
  }
  return decodeImpact(raw)
}
