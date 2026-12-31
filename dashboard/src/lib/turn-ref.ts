/** The number a turn reference ends with: the Keeper's own count of its turns. */
export function turnNumber(ref: string): number {
  return Number(ref.slice(ref.lastIndexOf('#') + 1))
}
