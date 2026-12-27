// A component of React 19 for each part, and one for each page. What an attribute
// of the part fills is a prop, typed by where it goes, and its slots are children
// and props.
import type { DefaultTreeAdapterTypes as Tree } from 'parse5'
import { slotOf } from '../../built.ts'
import { ASSET } from '../../compose.ts'
import type { Loss } from '../../loss.ts'
import { attributeOf, isBlank, isComment, isElement, isPlain, isText } from '../../tree.ts'
import { type Kind, typedTag } from './attributes.ts'
import { onOneLine } from './element.ts'
import { choosersIn, goesTo, openLists, valueOf } from './lists.ts'
import { attributesOf, type Components, hasHole, type Hole, PAGE, PAGES_CSS, partAt, piecesOf, scopeRootOf, textIn } from './part.ts'
import { isNumber, nameIn, openProps, type Prop, takenBy } from './props.ts'
import { spaceIn } from './space.ts'

export interface Written { readonly file: string; readonly text: string }

const WIDTH = 120
// These hold no words of their own, so white space inside them is never drawn at all.
const WORDLESS = new Set('colgroup clipPath datalist defs filter g linearGradient marker mask optgroup pattern picture radialGradient select svg symbol table tbody tfoot thead tr video audio'.split(' '))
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
/** A space that is drawn. JSX leaves out the white space at the ends of a line. */
const SPACE = "{' '}"
/** What a file here takes from React and from the browser. A part that is called react-node cannot have that name. */
const TAKEN = ['ReactNode', 'ComponentProps', 'CSSProperties', 'URL']
/** Two texts meet where something between them was taken out, and then they are one. */
function merged(nodes: readonly Tree.ChildNode[]): readonly Tree.ChildNode[] {
  const all: Tree.ChildNode[] = []
  for (const node of nodes) {
    const last = all.at(-1)
    if (last && isText(last) && isText(node)) all[all.length - 1] = { ...last, value: last.value + node.value }
    else all.push(node)
  }
  return all
}

export function reactFiles(components: Components, design: string, pictures: ReadonlyMap<string, string>): { readonly files: readonly Written[]; /** What each of them is called there. */ readonly called: ReadonlyMap<string, string>; readonly lost: readonly Loss[] } {
  const lists = openLists(components), propsOf = openProps(components, lists), lost: Loss[] = [], taken = new Set(TAKEN.map(name => name.toLowerCase())), called = new Map([...components.keys()].map(name => [name, nameIn(taken, name, 'capital')])), space = spaceIn(components)
  const files = [...components.values()].map((component): Written => {
    const { name, isPage, about, css, needs, tree } = component, { given, slots, chosen } = propsOf(name), inReact = called.get(name)!, file = `${inReact}.tsx`, types = new Set<string>(), others = new Map<string, string>(), names = new Set(taken), typed = nameIn(names, `${inReact}Props`, 'capital')
    const scoped = Boolean(css && scopeRootOf(component, components))
    const apart = (text: string) => piecesOf(text, component), slotIn = (node: Tree.Node) => { const slot = slotOf(node); return slot === undefined ? undefined : slots.get(slot) }
    const lose = (what: string, outcome: Loss['outcome'], say: string) => { lost.push({ in: `components/${file}`, what: `${name}: ${what}`, outcome, say }) }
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
    /** Words with props in them. An attribute that is one prop is not there where nobody gives that. */
    const filled = (text: string, whole = false, asCode = quoted): readonly Said[] => apart(text).map(piece => {
      if (typeof piece === 'string') return piece
      const { code, sure } = prop(piece, asCode)
      return { code: sure || whole ? code : `${code} ?? ''` }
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
          const key = property.startsWith('--') ? quoted(property) : property.toLowerCase().replace(/^-ms-/, 'ms-').replace(/-([a-z])/g, (_, c: string) => c.toUpperCase())
          // Said twice, it counts where it stands last: after a margin-top that a margin takes back.
          said.delete(key)
          said.set(key, words(light))
        } else if (declaration.trim()) lose('style', 'dropped', `React takes a style as names with values, and this is none: ${onOneLine(declaration.trim())}`)
      }
      return `{ ${[...said].map(([property, value]) => `${property}: ${value}`).join(', ')} } as CSSProperties`
    }
    /** An attribute as code for a prop of that kind, or none where the two do not go together. */
    const value = (kind: Kind, text: string): string | undefined => {
      const pieces = apart(text), [first] = pieces
      if (pieces.length === 1 && typeof first === 'object') {
        const { code, is, sure } = prop(first, words)
        // Any words turn it on, also none at all, as in the part itself.
        if (kind === 'switch' && is.kind === 'words') return sure ? 'true' : `${code} !== undefined`
        return is.kind === kind ? code : undefined
      }
      if (kind === 'words') return words(text)
      if (kind === 'style') return style(text)
      if (pieces.some(p => typeof p !== 'string')) return undefined
      // Of what is on or off, only hidden has a third way to be.
      if (kind === 'switch' && /^until-found$/i.test(text)) lose('hidden="until-found"', 'approximated', 'React knows hidden as on or off, so a search in the page does not open what stands in it.')
      return kind === 'switch' ? 'true' : kind === 'choice' ? (text ? quoted(text) : undefined) : isNumber(text) ? text : undefined
    }
    const written = (property: string, code: string) => (code === 'true' ? property : /^"/.test(code) && isLiteral(JSON.parse(code) as string) ? `${property}=${code}` : `${property}={${code}}`)

    // -- Elements. --
    /** What stands in the code for an element that React's types do not have. */
    const other = (tag: string): string => { const constant = others.get(tag) ?? nameIn(names, tag, 'capital'); others.set(tag, constant); return constant }
    const attributes = (element: Tree.Element): string[] => {
      const untyped: string[] = [], tag = element.tagName
      // An option is chosen on its list. A page knows no value of a list or of a field for several lines, and React does.
      const unsaid = tag === 'option' ? lists && 'selected' : tag === 'select' || tag === 'textarea' ? 'value' : undefined
      const all = attributesOf(element).flatMap(({ name: attribute, value: text }) => {
        if (attribute === unsaid) return []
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
    /** Which option is chosen in the lists that an element makes. The last one that says so counts, and where a prop leaves that open, the one before it. */
    const choices = (element: Tree.Element, named: (slot: string) => string): string[] => [...lists?.at(element) ?? []].flatMap(([slot, inside]) => {
      const all: string[] = []
      for (const one of choosersIn(inside, component).toReversed()) {
        const from = slotOf(one), on = from === undefined && (value('switch', attributeOf(one, 'selected')!) ?? 'true'), said = words(valueOf(one))
        all.push(from !== undefined ? chosen.get(from)! : on === 'true' ? said : `(${on} ? ${said} : undefined)`)
        if (on === 'true') break
      }
      return all.length ? [written(named(slot), all.join(' ?? '))] : []
    })
    const open = (tag: string, attrs: readonly string[], inside: readonly string[]): string => {
      const start = [tag, ...attrs].join(' ')
      if (!inside.length) return tag ? `<${start} />` : '<></>'
      const line = `<${start}>${inside.join('')}</${tag}>`
      if (line.length <= WIDTH && !line.includes('\n') && !(inside.length > 1 && inside.every(i => i.startsWith('<')))) return line
      // Words with a space at an end stay one text, as in the page. A browser rounds the place of each text, and what stands in two can be drawn a hair elsewhere.
      const lines = inside.map(i => (/^[<{]/.test(i) || !/^ | $/.test(i) ? i : `{${quoted(i)}}`))
      return `<${start}>\n${indented(lines.join('\n'), '  ')}\n</${tag}>`
    }
    const only = (inside: readonly string[]) => (inside.length === 1 && inside[0]!.startsWith('<') ? inside[0]! : open('', [], inside))
    /** The same as a value. Of a slot that got nothing it is nothing, where a fragment around it would be something. */
    const content = (inside: readonly string[]) => {
      const [first = ''] = inside
      if (inside.length !== 1 || /^(?:<|\{\/\*)/.test(first)) return only(inside)
      return first.startsWith('{') ? first.slice(1, -1) : quoted(first)
    }
    const element = (node: Tree.Element, root = false): string => {
      const tag = node.tagName, slot = slotIn(node), inner = partAt(components, node)
      if (slot !== undefined) {
        const otherwise = children(node)
        return `{${slot}${otherwise.length ? ` ?? ${content(otherwise)}` : ''}}`
      }
      if (inner) return part(node)
      // Mark top-level elements of scoped parts with `data-part` so `@scope` matches in React too.
      const scope = root && scoped && attributeOf(node, 'data-part') === undefined ? [written('data-part', quoted(name))] : []
      if (tag === 'textarea') return open(tag, [...attributes(node), ...scope, ...(textIn(node) ? [written('defaultValue', joined(filled(textIn(node))))] : [])], [])
      const inside = tag === 'style' ? [`{${joined(textIn(node).split(ASSET).map((text, i) => (i % 2 ? shown(text) : text)))}}`] : children(node)
      // Of the styles only those that one page wears alone stand in a component by themselves.
      return open(tag === 'style' && isPlain(node) ? tag : typedTag(tag) ?? other(tag), [...attributes(node), ...scope, ...choices(node, () => 'defaultValue')], inside)
    }
    /** Whether it gives something to a part whatever the props are. Space alone gives nothing, and a slot hands on what was given for it or stands in it. */
    const gives = (node: Tree.ChildNode): boolean => (isElement(node) ? slotIn(node) === undefined || node.childNodes.some(gives) : isText(node) && apart(node.value).some(p => typeof p === 'string' && !isBlank(p)))
    /** The props that it gives something with, as code that is nothing where they are nothing. */
    const handed = (node: Tree.ChildNode): string[] => {
      const slot = slotIn(node)
      if (isElement(node)) return slot === undefined ? [] : [slot, ...node.childNodes.flatMap(handed)]
      const holes = isText(node) ? apart(node.value).filter(p => typeof p !== 'string') : []
      return holes.map(hole => { const { code } = prop(hole); return `${code.includes('??') ? `(${code})` : code} || undefined` })
    }
    /** Another part, whose attributes are its props and whose content goes where its slots are. */
    const part = (node: Tree.Element): string => {
      const inner = propsOf(node.tagName), tag = called.get(node.tagName)!
      const props = attributesOf(node).flatMap(({ name: attribute, value: text }) => {
        const takes = inner.given.get(attribute)
        // An empty number or style is as good as none, unless the part has one of its own for when there is none.
        if (!takes || (text === '' && takes.otherwise === undefined && (takes.kind === 'number' || takes.kind === 'style'))) return []
        return [written(takes.name, value(takes.kind, text) ?? `(${words(text, true)}) as never`)]
      })
      props.push(...choices(node, slot => inner.chosen.get(slot)!))
      const into = (slot: string): string[] => {
        const all = node.childNodes.filter(c => goesTo(c) === slot).map(c => (isElement(c) ? { ...c, attrs: c.attrs.filter(a => a.name !== 'slot') } : c)), inside = children({ ...node, childNodes: all })
        if (all.some(gives)) return inside
        const maybe = all.flatMap(handed), any = maybe.map(code => (code.includes('||') ? `(${code})` : code)).join(' ?? ')
        if (maybe.length < 2 && inside.length < 2) return maybe.map(code => `{${code}}`)
        // Where nobody gives these, the space around them is nothing either.
        return maybe.length ? [`{${maybe.length > 1 ? `(${any})` : any} == null ? undefined : ${only(inside)}}`] : []
      }
      for (const [slot, property] of inner.slots) if (slot) {
        const inside = into(slot)
        if (inside.length) props.push(written(property, content(inside)))
      }
      return open(tag, props, inner.slots.has('') ? into('') : [])
    }

    // -- Words and white space. --
    const commented = (words: string) => words.trim().replaceAll('*/', '* /')
    const text = (words: string): string => (words === ' ' ? SPACE : isLiteral(words) ? words : `{${quoted(words)}}`)
    const children = (parent: Tree.ParentNode): string[] => {
      // What is given to a part can stand in the middle of a line there, and the page stands in a block, its body.
      const within = isElement(parent) ? parent.tagName : '', edge = parent === tree ? isPage : !partAt(components, parent) && (space.isBlock(parent) || within === 'button')
      const nodes = merged(parent.childNodes)
      return nodes.flatMap((node, i): string[] => {
        if (isElement(node)) return [element(node, parent === tree)]
        if (isComment(node)) return [`{/* ${commented(node.data)} */}`]
        if (!isText(node)) return []
        const before = nodes[i - 1], after = nodes[i + 1], opens = before ? space.isBlock(before) : edge, ends = after ? space.isBlock(after) : edge, exact = space.counts(node)
        if (isBlank(node.value) && (WORDLESS.has(within) || (!exact && (opens || ends)))) return []
        if (exact) return apart(node.value).map(p => (typeof p !== 'string' ? `{${prop(p).code}}` : /^\s|\s$/.test(p) ? `{${quoted(p)}}` : text(p)))
        const pieces = apart(node.value.replace(/[ \t\n\r\f]+/g, ' '))
        return pieces.flatMap((piece, k) => {
          if (typeof piece !== 'string') return [`{${prop(piece).code}}`]
          const left = k === 0 && opens ? piece.replace(/^ /, '') : piece, words = k === pieces.length - 1 && ends ? left.replace(/ $/, '') : left
          return words ? [text(words)] : []
        })
      })
    }

    const inside = children(tree), drawn = only(inside), slotted = [...slots.values()]
    if (slotted.length) types.add('ReactNode')
    for (const { type } of given.values()) for (const used of ['ComponentProps', 'CSSProperties']) if (type.startsWith(used)) types.add(used)
    const shape = [...[...given.values()].map(p => `  ${p.name}?: ${p.type}`), ...[...chosen.values()].map(choice => `  ${choice}?: string`), ...slotted.map(slot => `  ${slot}?: ReactNode`)]
    const start = ({ kind, otherwise }: Prop) => (otherwise === undefined ? '' : ` = ${value(kind, otherwise) ?? quoted(otherwise)}`)
    const taking = [...[...given.values()].map(p => `${p.name}${start(p)}`), ...chosen.values(), ...slotted]
    return { file, text: [
      ...(isPage
        ? [name === PAGE ? `// The page of ${design}.${css ? ` Its styles are in ${inReact}.css, which a site loads after the others.` : ''}`
          : `// The page ${name} of ${design}.${css ? ` What all pages wear is in ${PAGES_CSS}, which a site loads after the others.` : ''}`]
        : [`// ${onOneLine(`The part ${name} of ${design}.`)}${css ? ` Its styles are in ${name}.css, which a site loads once.` : ''}`]),
      ...(types.size ? [`import type { ${[...types].sort().join(', ')} } from 'react'`] : []),
      ...[...needs].map(n => `import { ${called.get(n)} } from './${called.get(n)}'`),
      ...[...others].map(([tag, constant]) => `\n/** React's types have no such element. */\nconst ${constant} = ${JSON.stringify(tag)} as string as 'div'`),
      ...(Pictures ? [`\n/** Where the pictures are, by the names that they have in the design. */\nconst ${Pictures}: Readonly<Record<string, string>> = {\n${[...pictures].map(([name, file]) => `  ${quoted(name)}: ${addressOf(file)},`).join('\n')}\n}`] : []),
      ...(shape.length ? [`\nexport interface ${typed} {\n${shape.join('\n')}\n}`] : []),
      `\n${about.map(say => `/** ${commented(say)} */\n`).join('')}export function ${inReact}(${taking.length ? `{ ${taking.join(', ')} }: ${typed}` : ''}) {`,
      `  return ${drawn.includes('\n') ? `(\n${indented(drawn, '    ')}\n  )` : drawn}`,
      '}', '',
    ].join('\n') }
  })
  return { files, called, lost }
}
