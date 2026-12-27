// What the components of a release make, for tests: they need React only to
// hand their elements on, and here an element is what it is made of.
import { transformSync } from 'esbuild'

export interface Drawn { readonly tag: string; readonly props: Readonly<Record<string, unknown>>; readonly inside: readonly unknown[] }
/** Runs the component of a file and gives back the elements that it makes. */
export function run(files: ReadonlyMap<string, string>, name: string, props: Readonly<Record<string, unknown>>): Drawn {
  const h = (tag: unknown, given: Record<string, unknown> | null, ...inside: unknown[]): unknown => {
    const kept = inside.flat(9).filter(i => i !== undefined && i !== null)
    return typeof tag === 'function' ? (tag as (props: object) => unknown)({ ...given, ...(kept.length ? { children: kept } : {}) }) : tag === null ? kept : { tag, props: given ?? {}, inside: kept }
  }
  const load = (file: string): Record<string, (props: object) => Drawn> => {
    const { code } = transformSync(files.get(file)!, { loader: 'tsx', jsx: 'transform', jsxFactory: 'h', jsxFragment: 'null', format: 'cjs', define: { 'import.meta.url': '"file:///release/components/"' } }), out = { exports: {} }
    new Function('module', 'exports', 'require', 'h', code)(out, out.exports, (from: string) => load(`${from.slice('./'.length)}.tsx`), h)
    return out.exports
  }
  return load(`${name}.tsx`)[name]!(props)
}

/** React has names of its own for some attributes, and leaves one out that is undefined or false. */
const AS_WRITTEN: Readonly<Record<string, string>> = { defaultChecked: 'checked', className: 'class' }
/** What React makes of its elements, as markup. */
export const markupOf = (one: unknown): string => {
  if (Array.isArray(one)) return one.map(markupOf).join('')
  if (typeof one === 'string') return one
  const { tag, props, inside } = one as Drawn, attributes = Object.entries(props).filter(([, value]) => value !== undefined && value !== false)
  return `<${tag}${attributes.map(([name, value]) => ` ${AS_WRITTEN[name] ?? name}="${value === true ? '' : value}"`).join('')}>${inside.map(markupOf).join('')}${tag === 'input' ? '' : `</${tag}>`}`
}
