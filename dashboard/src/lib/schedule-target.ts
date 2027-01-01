/** An edit starts a new instance. An earlier instance's uncertain result
 * must not be released by the new one or prevent acting on the new one. */
export function scheduleTarget(id: string, instance: string | null): string {
  return JSON.stringify([id, instance])
}
