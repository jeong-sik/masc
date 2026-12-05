/**
 * Detach guard for the Lane Add-ons tab (#57322).
 *
 * Detaching a declared install also deletes its declaration file, so the tab
 * asks first, naming the target. A manual instance has no declaration file and
 * detaches as before. The attach response, when it names the new instance,
 * moves the selection onto it.
 */

export const DECLARATION_DELETED_NOTICE = '선언 파일이 지워집니다'

export interface DetachTarget {
  readonly instanceId: string
  readonly name: string
  readonly sourcePath: string | null
}

/** A declared install owns a declaration file; a manual instance does not. */
export const detachDeletesDeclaration = (target: DetachTarget): boolean => target.sourcePath !== null

export const detachConfirmText = (target: DetachTarget): string =>
  `${target.name} (${target.instanceId}) 을(를) Detach 합니다. ${DECLARATION_DELETED_NOTICE}.`

const recordOf = (value: unknown): Record<string, unknown> | null =>
  typeof value === 'object' && value !== null && !Array.isArray(value)
    ? value as Record<string, unknown>
    : null

/** The instance a successful attach created, when the response names one. */
export const attachedInstanceId = (response: unknown): string | null => {
  const top = recordOf(response)
  if (top === null) return null
  const direct = top.instance_id
  if (typeof direct === 'string' && direct.trim() !== '') return direct
  const nested = recordOf(top.instance)?.instance_id
  return typeof nested === 'string' && nested.trim() !== '' ? nested : null
}

/** `declaration.outcome` of a detach response; `not_declared` for a manual instance. */
export const detachDeclarationOutcome = (response: unknown): string | null => {
  const outcome = recordOf(recordOf(response)?.declaration)?.outcome
  return typeof outcome === 'string' ? outcome : null
}
