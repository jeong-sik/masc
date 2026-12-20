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
  /** The declaration file the declaration list shows for this module. */
  readonly sourcePath: string | null
  /** The instance row names the declaration that owns it (`configuration`). */
  readonly ownedByDeclaration: boolean
}

/**
 * The server removes the declaration when the instance has a configuration
 * owner, whether or not the declaration list has loaded it yet: before the
 * first configuration pulse the list is empty and `sourcePath` is null while
 * the instance row already names its owner. Either one asks first.
 */
export const detachDeletesDeclaration = (target: DetachTarget): boolean =>
  target.sourcePath !== null || target.ownedByDeclaration

export const detachConfirmText = (target: DetachTarget): string =>
  `${target.name} (${target.instanceId}) 실행을 종료합니다. 등록을 해제하면 ${DECLARATION_DELETED_NOTICE}.`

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
