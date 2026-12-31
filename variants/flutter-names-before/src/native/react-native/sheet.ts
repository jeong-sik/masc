// The styles of one file, and what that file takes from React Native.
import { type Code, indented, naming } from '../code.ts'
import { Live, type Style, type Value, valued } from './code.ts'

/** What an element wears: styles of the sheet by their names, and those that go with what a component is given. */
export type Styles = readonly string[]
/** `style={styles.title}`, or none for what wears nothing. */
export function wearing(styles: Styles, name = 'style'): string | undefined {
  const [only, more] = styles
  return only === undefined ? undefined : `${name}={${more === undefined ? only : `[${styles.join(', ')}]`}}`
}

const WIDE = 100
export interface Sheet {
  /** Views that are called the same and wear the same share it. */
  readonly styled: (called: string, style: Style, ...sets: readonly (string | undefined)[]) => Styles
  readonly use: (name: string) => string
  readonly uses: ReadonlySet<string>
  readonly code: () => Code
}
/** `taken` are the names of styles that the file has besides these. */
export function sheeting(taken: readonly string[] = []): Sheet {
  const sheet = new Map<string, { readonly name: string; readonly code: Code }>(), uses = new Set<string>(), once = naming()
  for (const name of taken) once(name)
  const said = ([key, value]: readonly [string, Value]) => `${key}: ${valued(value)}`
  const styled: Sheet['styled'] = (called, style, ...sets) => {
    const each = Object.entries(style), live = each.filter(([, value]) => value instanceof Live), moving = live.length ? [`{ ${live.map(said).join(', ')} }`] : []
    const all = [...sets.flatMap(set => (set === undefined ? [] : [`...${set}`])), ...each.filter(([, value]) => !(value instanceof Live)).map(said)], its = all.join(', '), key = `${called}: ${its}`, known = sheet.get(key)
    if (!all.length) return moving
    const name = known?.name ?? once(called), line = `${name}: { ${its} },`
    if (!known) sheet.set(key, { name, code: line.length <= WIDE ? [line] : [`${name}: {`, ...indented(all.map(one => `${one},`)), '},'] })
    return [`styles.${name}`, ...moving]
  }
  return { styled, use: name => { uses.add(name); return name }, uses, code: () => [...sheet.values()].flatMap(({ code }) => code) }
}
