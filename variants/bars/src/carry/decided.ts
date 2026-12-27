// What a foundation decided, for the files that a release tells it in.
import type { Expression, Value } from '../expression.ts'
import type { Definition, Foundation } from '../foundation.ts'
import type { Values } from '../values.ts'

export interface Decided { readonly read: Foundation; readonly values: Values }

export const hasDark = ({ values }: Decided, name: string): boolean => values.get(name)?.dark !== undefined

/** What a name comes to on a light screen or on a dark one. */
export function valueOf({ values }: Decided, name: string, dark: boolean): Value {
  const settled = values.get(name)
  if (!settled) throw new Error(`${name} has no value`)
  return (dark ? settled.dark : undefined) ?? settled.light
}

/** How a name is made there. */
export const madeOf = (d: Definition, dark: boolean): Expression => (dark ? d.dark : undefined) ?? d.value

/** The same as its author wrote it. */
export function writtenOf({ text }: Definition, dark: boolean): string {
  const [light = '', other] = text.split('|')
  return (dark && other ? other.trim().slice('dark:'.length) : light).trim()
}
