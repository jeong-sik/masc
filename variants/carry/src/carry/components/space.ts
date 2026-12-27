// Where the white space between tags is drawn. A page drops what stands beside a
// block and at the ends of what a block holds, and a component is easier to read
// without it. Any style of the page or of another part can change that: it puts
// a block in a line, takes it out of its place, or says that every space counts.
import type { DefaultTreeAdapterTypes as Tree } from 'parse5'
import { slotOf } from '../../built.ts'
import { COMMENT, WORDS } from '../../still.ts'
import { attributeOf, isBlank, isElement, isText, nodesOf } from '../../tree.ts'
import { type Components, hasHole, partAt, textIn } from './part.ts'

const BLOCKS = new Set(('address article aside blockquote br caption center dd details div dl dt fieldset figcaption figure footer form h1 h2 h3 h4 h5 h6 header hgroup hr legend li main menu ' +
  'nav ol option p pre search section summary table tbody td tfoot th thead tr ul').split(' '))

/** Declarations after which a block may not part the words beside it. */
const MOVES = /^(?:display\s*:[^]*\b(?:inline|contents|ruby|none|var)|float\s*:(?!\s*none)|position\s*:\s*(?:absolute|fixed|var)|all\s*:)/i
const KEEPS = /^white-space(?:-collapse)?\s*:\s*(?:pre|break-spaces|preserve|var)/i
const UNREAD = new RegExp(`${COMMENT}|${WORDS}`, 'g')
/** What stands in brackets in a selector is not read: `li:not(.a)` is about an li. */
const BRACKETS = /\((?:[^()]|\([^()]*\))*\)|\[[^\]]*(?:\]|$)/g

/** The selectors of the rules that declare such a thing, each as it stands before its own brace. A rule can stand in another. */
function selectorsOf(css: string, such: RegExp): readonly string[] {
  const text = `${css.replace(UNREAD, '')}}`, open: string[] = [], found: string[] = []
  let from = 0
  for (const { 0: sign, index } of text.matchAll(/[{};]/g)) {
    const said = text.slice(from, index).trim(), around = open.at(-1)
    if (sign === '{') open.push(said)
    else if (around !== undefined && such.test(said)) found.push(around)
    if (sign === '}') open.pop()
    from = index + 1
  }
  return found
}

/** Whether a rule can be about an element, by the names in the last piece of its selector. What they do not tell is taken for yes. */
function canMean(selector: string, element: Tree.Element): boolean {
  if (/^@|\\/.test(selector)) return true
  const has = (attribute: string, name: string) => { const value = attributeOf(element, attribute) ?? ''; return hasHole(value) || value.split(/\s+/).includes(name) }
  return selector.replace(BRACKETS, '').split(',').some(one => {
    const last = one.trim().split(/[\s>+~]+/).at(-1)!, tag = /^[a-z][\w-]*/i.exec(last)?.[0]
    // What is drawn before or after an element is not the element.
    return !/::|:(?:before|after|first-line|first-letter)$/.test(last) && (!tag || tag.toLowerCase() === element.tagName.toLowerCase()) &&
      [...last.matchAll(/([.#])([^.#:&]+)/g)].every(([, kind, name]) => has(kind === '.' ? 'class' : 'id', name!))
  })
}

export interface Space {
  /** Whether an element is a block in every place that it has, whatever a style says. One that stands for a part is what the part draws. */
  readonly isBlock: (node: Tree.Node | undefined) => boolean
  /** Whether every space counts where a node of a part stands. */
  readonly counts: (node: Tree.ChildNode) => boolean
}

export function spaceIn(components: Components): Space {
  const all = [...components.values()], elements = all.flatMap(c => [...nodesOf(c.tree)].filter(isElement))
  const css = [...all.map(c => c.css), ...elements.filter(e => e.tagName === 'style').map(textIn)]
  const is = (such: RegExp) => {
    const selectors = css.flatMap(one => selectorsOf(one, such))
    return (element: Tree.Element) => (attributeOf(element, 'style') ?? '').split(';').some(one => such.test(one.trim())) || selectors.some(selector => canMean(selector, element))
  }
  const moves = is(MOVES), keeps = is(KEEPS), places = Map.groupBy(elements.filter(e => partAt(components, e)), (e): Tree.Node => partAt(components, e)!.tree)
  const isBlock = (node: Tree.Node | undefined): boolean => {
    if (!node || !isElement(node)) return false
    const drawn = partAt(components, node)?.tree.childNodes.filter(n => !(isText(n) && isBlank(n.value)))
    return drawn ? drawn.length > 0 && drawn.every(isBlock) : BLOCKS.has(node.tagName) && attributeOf(node, 'hidden') === undefined && !moves(node)
  }
  return {
    isBlock,
    counts: node => {
      // What holds something hands this on to it: in its own tree, in the slot that it is given to, and wherever its part is put.
      const seen = new Set<Tree.Node>(), left: Tree.Node[] = [node]
      for (let next = left.pop(); next; next = left.pop()) {
        if (seen.has(next)) continue
        seen.add(next)
        if (isElement(next) && (next.tagName === 'pre' || keeps(next))) return true
        const holder = 'parentNode' in next ? next.parentNode : null, inner = holder && partAt(components, holder), slot = isElement(next) ? attributeOf(next, 'slot') ?? '' : ''
        left.push(...(holder ? [holder] : places.get(next) ?? []), ...(inner ? [...nodesOf(inner.tree)].filter(n => slotOf(n) === slot) : []))
      }
      return false
    },
  }
}
