import type { PatReach, PermissionSetRecord, PermissionSetWirePayload } from './wire'

/** Permissions are canonicalized by the server. Order is immaterial,
 * whereas an explicit empty selection and "all" are opposite choices. */
function sameSelection(left: PatReach, right: PatReach): boolean {
  if (left === 'all' || right === 'all') return left === right
  if (left.length !== right.length) return false
  const values = new Set(left)
  return values.size === left.length && new Set(right).size === right.length && right.every(value => values.has(value))
}

export function savedAs(record: PermissionSetRecord, sent: PermissionSetWirePayload): boolean {
  return !record.revocationPending && record.name === sent.name
    && sameSelection(record.permissions, sent.permissions)
    && sameSelection(record.scope.runtimes, sent.scope.runtimes)
    && sameSelection(record.scope.allowedEffects, sent.scope.allowed_effects)
}

/** Only a change already seen by this page can be detected here. The
 * route accepts concurrent admin writes in their commit order. */
export function sameEdition(current: PermissionSetRecord | undefined, opened: PermissionSetRecord): boolean {
  return current !== undefined && current.id === opened.id && current.name === opened.name
    && current.createdAtMs === opened.createdAtMs && current.revisedAtMs === opened.revisedAtMs
    && current.revocationPending === opened.revocationPending
    && sameSelection(current.permissions, opened.permissions)
    && sameSelection(current.scope.runtimes, opened.scope.runtimes)
    && sameSelection(current.scope.allowedEffects, opened.scope.allowedEffects)
}
