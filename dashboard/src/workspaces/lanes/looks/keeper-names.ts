import { useLayoutEffect, useRef } from 'react'

/** A refresh can reorder the roster or replace every row without changing the addresses.
 * Keep in-flight reads and connection checks while membership stays the same. */
export function useKeeperNames(
  keepers: readonly { readonly name: string }[],
  omit?: ReadonlyMap<string, unknown>,
): readonly string[] {
  const previous = useRef<readonly string[]>([])
  const next = keepers.flatMap(({ name }) => omit?.has(name) ? [] : [name]).sort()
  const known = previous.current
  const names = known.length === next.length && known.every((name, i) => name === next[i]) ? known : next
  useLayoutEffect(() => { previous.current = names }, [names])
  return names
}
