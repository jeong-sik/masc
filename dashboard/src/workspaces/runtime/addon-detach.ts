/** Lanes → Add-ons: the worker an attach started, which the selection then moves onto. */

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
