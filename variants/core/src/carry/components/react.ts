// A component of React 19 for each part. What an attribute of the part fills is
// a prop, typed by where it goes, and its slots are children and props.
import type { DefaultTreeAdapterTypes as Tree } from 'parse5'
import { ASSET } from '../../compose.ts'
import { slotOf } from '../../expand.ts'
import type { Loss } from '../../loss.ts'
import { attributeOf, isElement, isText, nodesOf } from '../../tree.ts'
import { type Kind, typedTag } from './attributes.ts'
import { onOneLine } from './element.ts'
import { attributesOf, type Components, hasHole, type Hole, partAt, piecesOf, textIn } from './part.ts'
import { isNumber, nameIn, openProps, type Prop, takenBy } from './props.ts'

export interface Written { readonly file: string; readonly text: string }

const WIDTH = 120
// White space beside a block and at the ends of what it holds is never drawn, as long as no style puts the block in a line.
const BLOCKS = new Set(('address article aside blockquote br caption center dd details dialog div dl dt fieldset figcaption figure footer form h1 h2 h3 h4 h5 h6 header hgroup hr legend li main menu ' +
  'nav ol option p pre search section summary table tbody td tfoot th thead tr ul').split(' '))
// These hold no words of their own, so white space inside them is never drawn at all.
const WORDLESS = new Set('colgroup clipPath datalist defs filter g linearGradient marker mask optgroup pattern picture radialGradient select svg symbol table tbody tfoot thead tr video audio'.split(' '))
const IN_LINE = /display\s*:\s*(inline|contents|ruby)/i, KEEPS_SPACE = /white-space(-collapse)?\s*:\s*(pre|break-spaces|preserve)/i

const DECLARATION = /(?:\{[\w-]+(?:=[^}]*)?\}|"(?:[^"\\]|\\[^])*"|'(?:[^'\\]|\\[^])*'|\((?:[^()]|\([^()]*\))*\)|[^;])+/g
// Letters that nobody sees, some of which end a line of code.
const UNSEEN = /[\u0000-\u001f\u007f-\u00a0\u00ad\u200b-\u200f\u2028-\u202f\u2060\ufeff]/g
const escaped = (text: string) => text.replace(UNSEEN, c => (c === '\n' ? '\\n' : `\\u${c.charCodeAt(0).toString(16).padStart(4, '0')}`))
const quoted = (text: string) => escaped(JSON.stringify(text))
/** What stands among the words of an attribute: the address of a picture, whose name can have holes, and a hole. */
const FILLED = /asset:((?:[\w./-]|\{[\w-]+(?:=[^}]*)?\})+)|\{[\w-]+(?:=[^}]*)?\}/g
/** Whether words mean themselves in JSX. */
const isLiteral = (text: string) => !/[{}<>&\\"]/.test(text) && escaped(text) === text
const indented = (text: string, by: string) => by + text.replaceAll('\n', `\n${by}`)

/** `around` is the sheet, whose styles can say that every space counts. */
export function reactFiles(components: Components, design: string, pictures: ReadonlyMap<string, string>, around: string): { readonly files: readonly Written[]; /** What each part is called there. */ readonly called: ReadonlyMap<string, string>; readonly lost: readonly Loss[] } {
  const propsOf = openProps(components), lost: Loss[] = [], taken = new Set<string>(), called = new Map([...components.keys()].map(name => [name, nameIn(taken, name, 'capital')]))
  const files = [...components.values()].map((component): Written => {
    const { name, css, needs, tree } = component, { given, slots } = propsOf(name), inReact = called.get(name)!, file = `${inReact}.tsx`, types = new Set<string>(), others = new Map<string, string>(), names = new Set(taken)
    const lose = (what: string, outcome: Loss['outcome'], say: string) => { lost.push({ in: `components/${file}`, what: `${name}: ${what}`, outcome, say }) }
    const styles = [css, ...[...nodesOf(tree)].flatMap(n => (isElement(n) ? [attributeOf(n, 'style') ?? '', n.tagName === 'style' ? textIn(n) : ''] : []))].join('\n'), inLine = IN_LINE.test(styles), keeps = KEEPS_SPACE.test(styles + around)
    let Pictures: string | undefined

    // -- Values. --
    const prop = ({ name: hole, otherwise }: Hole, asCode = quoted): { readonly code: string; readonly is: Prop; readonly sure: boolean } => {
      const is = given.get(hole)!, own = is.otherwise === undefined ? otherwise : undefined
      return { is, code: own === undefined ? is.name : `${is.name} ?? ${asCode(own)}`, sure: (own ?? is.otherwise) !== undefined }
    }
    type Said = string | { readonly code: string }
    const joined = (parts: readonly Said[]): string => {
      const [first] = parts
      if (parts.length === 1 && typeof first === 'object') return first.code
      return parts.every(p => typeof p === 'string') ? quoted(parts.join('')) : `\`${parts.map(p => (typeof p === 'string' ? escaped(p.replace(/[\\`]|\$\{/g, '\\$&')) : `\${${p.code}}`)).join('')}\``
    }
    /** Words with props in them. An attribute that is one prop, and is given nothing, is not there. */
    const filled = (text: string, whole = false, asCode = quoted): readonly Said[] => piecesOf(text).map(piece => {
      if (typeof piece === 'string') return piece
      const { code, sure } = prop(piece, asCode)
      return { code: sure ? code : whole ? `${code} || undefined` : `${code} ?? ''` }
    })
    const addressOf = (file: string) => `new URL('../pictures/${file}', import.meta.url).href`
    const shown = (picture: string): Said => {
      const file = pictures.get(picture)
      if (!hasHole(picture)) return file ? { code: addressOf(file) } : `asset:${picture}`
      Pictures ??= nameIn(names, 'pictures', 'capital')
      return { code: `${Pictures}[${joined(filled(picture))}]` }
    }
    /** The same in an attribute, where the pictures of the design have their addresses. It `can` be missing. */
    const words = (text: string, can = false): string => {
      const parts: Said[] = []
      let from = 0
      for (const { 0: all, 1: picture, index } of text.matchAll(FILLED)) {
        parts.push(text.slice(from, index), ...(picture === undefined ? filled(all, can && all === text, words) : [shown(picture)]))
        from = index + all.length
      }
      return joined([...parts, text.slice(from)].filter(p => p !== ''))
    }
    const style = (text: string): string => {
      types.add('CSSProperties')
      const said = new Map<string, string>()
      for (const [declaration] of text.matchAll(DECLARATION)) {
        const [, property, value] = /^\s*(--[^\s:{]+|-?[a-z][a-z-]*)\s*:\s*([^]+?)\s*$/i.exec(declaration) ?? [], light = value?.replace(/\s*!\s*important$/i, '')
        if (property && light) {
          if (light !== value) lose(property, 'approximated', 'React has no !important in a style, so the value stands there without it.')
          said.set(property.startsWith('--') ? quoted(property) : property.toLowerCase().replace(/^-ms-/, 'ms-').replace(/-([a-z])/g, (_, c: string) => c.toUpperCase()), words(light))
        } else if (declaration.trim()) lose('style', 'dropped', `React takes a style as names with values, and this is none: ${onOneLine(declaration.trim())}`)
      }
      return `{ ${[...said].map(([property, value]) => `${property}: ${value}`).join(', ')} } as CSSProperties`
    }
    /** An attribute as code for a prop of that kind, or none where the two do not go together. */
    const value = (kind: Kind, text: string): string | undefined => {
      const pieces = piecesOf(text), [first] = pieces
      if (pieces.length === 1 && typeof first === 'object') {
        const { code, is, sure } = prop(first, words)
        // What was given as nothing is not there, as in the part itself.
        return is.kind !== kind ? undefined : kind === 'words' && !sure ? `${code} || undefined` : code
      }
      if (kind === 'words') return words(text)
      if (kind === 'style') return style(text)
      if (pieces.some(p => typeof p !== 'string')) return undefined
      return kind === 'switch' ? 'true' : kind === 'choice' ? quoted(text) : isNumber(text) ? text : undefined
    }
    const written = (property: string, code: string) => (code === 'true' ? property : /^"/.test(code) && isLiteral(JSON.parse(code) as string) ? `${property}=${code}` : `${property}={${code}}`)

    // -- Elements. --
    /** What stands in the code for an element that React's types do not have. */
    const other = (tag: string): string => { const constant = others.get(tag) ?? nameIn(names, tag, 'capital'); others.set(tag, constant); return constant }
    const attributes = (element: Tree.Element): string[] => {
      const untyped: string[] = []
      const all = attributesOf(element).flatMap(({ name: attribute, value: text }) => {
        const takes = takenBy(element, attribute), code = takes && value(takes.kind, text)
        if (takes && code !== undefined) return [written(takes.name, code)]
        // React hands on what its types do not know.
        const property = takes?.name ?? attribute
        // Nor do they look at a name with a hyphen that they do not know.
        if (!takes && /^[a-z][\w]*-[\w-]*$/.test(attribute)) return [written(attribute, words(text, true))]
        untyped.push(`${quoted(property)}: ${words(text, true)}`)
        return []
      })
      return untyped.length ? [...all, `{...({ ${untyped.join(', ')} } as object)}`] : all
    }
    const open = (tag: string, attrs: readonly string[], inside: readonly string[]): string => {
      const start = [tag, ...attrs].join(' ')
      if (!inside.length) return tag ? `<${start} />` : '<></>'
      const line = `<${start}>${inside.join('')}</${tag}>`
      if (line.length <= WIDTH && !line.includes('\n') && !(inside.length > 1 && inside.every(i => i.startsWith('<')))) return line
      // JSX leaves out the white space at the ends of a line, so a space that is drawn is written there.
      const lines = inside.map(i => (/^[<{]/.test(i) ? i : i.replace(/^ | $/g, "{' '}")))
      return `<${start}>\n${indented(lines.join('\n'), '  ')}\n</${tag}>`
    }
    const only = (inside: readonly string[]) => (inside.length === 1 && inside[0]!.startsWith('<') ? inside[0]! : open('', [], inside))
    /** The same as a value. Of a slot that got nothing it is nothing, where a fragment around it would be something. */
    const content = (inside: readonly string[]) => { const [first = ''] = inside; return inside.length === 1 && /^\{(?!\/\*)/.test(first) ? first.slice(1, -1) : only(inside) }
    const element = (node: Tree.Element, exact: boolean): string => {
      const tag = node.tagName, slot = slotOf(node), inner = partAt(components, node)
      if (slot !== undefined) {
        const otherwise = children(node, exact)
        return `{${slots.get(slot)}${otherwise.length ? ` ?? ${content(otherwise)}` : ''}}`
      }
      if (inner) return part(node, exact)
      if (tag === 'textarea') return open(tag, [...attributes(node), ...(textIn(node) ? [written('defaultValue', joined(filled(textIn(node))))] : [])], [])
      const inside = tag === 'style' ? [`{${joined(textIn(node).split(ASSET).map((text, i) => (i % 2 ? shown(text) : text)))}}`] : children(node, exact || tag === 'pre')
      return open(typedTag(tag) ?? other(tag), attributes(node), inside)
    }
    /** Another part, whose attributes are its props and whose content goes where its slots are. */
    const part = (node: Tree.Element, exact: boolean): string => {
      const inner = propsOf(node.tagName), tag = called.get(node.tagName)!
      const props = attributesOf(node).flatMap(({ name: attribute, value: text }) => {
        const takes = inner.given.get(attribute)
        // A name that is given nothing is as good as not given, but for one that has words of its own.
        if (!takes || (text === '' && takes.kind !== 'words' && takes.otherwise === undefined)) return []
        return [written(takes.name, value(takes.kind, text) ?? `(${words(text, true)}) as never`)]
      })
      const goes = (child: Tree.ChildNode) => (isElement(child) ? attributeOf(child, 'slot') ?? '' : '')
      const into = (slot: string) => children({ ...node, childNodes: node.childNodes.filter(c => goes(c) === slot).map(c => (isElement(c) ? { ...c, attrs: c.attrs.filter(a => a.name !== 'slot') } : c)) }, exact)
      for (const [slot, property] of inner.slots) if (slot) {
        const inside = into(slot)
        if (inside.length) props.push(`${property}={${content(inside)}}`)
      }
      return open(tag, props, inner.slots.has('') ? into('') : [])
    }

    // -- Words and white space. --
    const isBlock = (node: Tree.Node | undefined) => !inLine && !!node && isElement(node) && BLOCKS.has(node.tagName)
    const isComment = (node: Tree.Node): node is Tree.CommentNode => node.nodeName === '#comment'
    const commented = (node: Tree.CommentNode) => node.data.trim().replaceAll('*/', '* /')
    const text = (words: string): string => (words === ' ' ? "{' '}" : isLiteral(words) ? words : `{${quoted(words)}}`)
    const children = (parent: Tree.ParentNode, exact: boolean): string[] => {
      const within = isElement(parent) ? parent.tagName : '', edge = isBlock(parent) || within === 'button'
      // What stands before the markup of a part is about all of it.
      const nodes = parent.childNodes.filter(n => !(isComment(n) && !within))
      return nodes.flatMap((node, i): string[] => {
        if (isElement(node)) return [element(node, exact)]
        if (isComment(node)) return [`{/* ${commented(node)} */}`]
        if (!isText(node)) return []
        const before = nodes[i - 1], after = nodes[i + 1], opens = before ? isBlock(before) : edge, ends = after ? isBlock(after) : edge
        if (!exact && !/[^ \t\n\r\f]/.test(node.value) && (opens || ends || WORDLESS.has(within))) return []
        if (exact || keeps) return piecesOf(node.value).map(p => (typeof p !== 'string' ? `{${prop(p).code}}` : /^\s|\s$/.test(p) ? `{${quoted(p)}}` : text(p)))
        const pieces = piecesOf(node.value.replace(/[ \t\n\r\f]+/g, ' '))
        return pieces.flatMap((piece, k) => {
          if (typeof piece !== 'string') return [`{${prop(piece).code}}`]
          const left = k === 0 && opens ? piece.replace(/^ /, '') : piece, words = k === pieces.length - 1 && ends ? left.replace(/ $/, '') : left
          return words ? [text(words)] : []
        })
      })
    }

    const drawn = only(children(tree, false)), slotted = [...slots.values()], about = tree.childNodes.filter(isComment).map(node => `/** ${commented(node)} */\n`).join('')
    if (slotted.length) types.add('ReactNode')
    for (const { type } of given.values()) for (const used of ['ComponentProps', 'CSSProperties']) if (type.startsWith(used)) types.add(used)
    const shape = [...[...given.values()].map(p => `  ${p.name}?: ${p.type}`), ...slotted.map(slot => `  ${slot}?: ReactNode`)]
    const start = ({ kind, otherwise }: Prop) => (otherwise === undefined ? '' : ` = ${value(kind, otherwise) ?? quoted(otherwise)}`)
    const taking = [...[...given.values()].map(p => `${p.name}${start(p)}`), ...slotted]
    return { file, text: [
      `// ${onOneLine(`The part ${name} of ${design}.`)}${css ? ` Its styles are in ${name}.css, which a page takes once.` : ''}`,
      ...(types.size ? [`import type { ${[...types].sort().join(', ')} } from 'react'`] : []),
      ...[...needs].map(n => `import { ${called.get(n)} } from './${called.get(n)}'`),
      ...[...others].map(([tag, constant]) => `\n/** React's types have no such element. */\nconst ${constant} = ${JSON.stringify(tag)} as string as 'div'`),
      ...(Pictures ? [`\n/** Where the pictures are, by the names that they have in the design. */\nconst ${Pictures}: Readonly<Record<string, string>> = {\n${[...pictures].map(([name, file]) => `  ${quoted(name)}: ${addressOf(file)},`).join('\n')}\n}`] : []),
      ...(shape.length ? [`\nexport interface ${inReact}Props {\n${shape.join('\n')}\n}`] : []),
      `\n${about}export function ${inReact}(${taking.length ? `{ ${taking.join(', ')} }: ${inReact}Props` : ''}) {`,
      `  return ${drawn.includes('\n') ? `(\n${indented(drawn, '    ')}\n  )` : drawn}`,
      '}', '',
    ].join('\n') }
  })
  return { files, called, lost }
}
