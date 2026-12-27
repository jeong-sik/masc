// A custom element for each part, which a page takes as it is: no framework and
// no build. It keeps its host node in place with `display: contents` and renders
// into its children via `replaceChildren`, so VDOM frameworks (React, Vue, Svelte)
// can reconcile and re-render it without losing the host element.
import { HOLE, ONE_HOLE, slotOf } from '../../built.ts'
import { ASSET, picture } from '../../compose.ts'
import { ADDRESSES, RUNS } from '../../still.ts'
import { isElement, nodesOf, partOf, written } from '../../tree.ts'
import { ANY_PICTURE, type Component, type Components, elementOf, hasHole, partAt } from './part.ts'

// A page can hold such a file inside itself. Its parser would end the script at these.
const ENDS = /<(?=\/script|!--)/gi
/** Words inside a comment of one line, which nothing in them can end. */
export const onOneLine = (text: string): string => text.replace(/[\n\r\u2028\u2029]+/g, ' ').replace(ENDS, '< ')
/** Words inside a template literal. */
const inLiteral = (text: string) => text.replace(/[\\`]|\$\{/g, '\\$&').replace(ENDS, '<\\')

/** Stands for the folder of the pictures until the markup is a literal. The parser lets no text have this letter. */
const FOLDER = '\0'
const markupOf = (component: Component, pictures: ReadonlyMap<string, string>): string => {
  const tree = partOf(written(component.tree))
  picture(tree, name => { const file = pictures.get(name); return file && `${FOLDER}${file}` })
  return inLiteral(written(tree)).replaceAll(FOLDER, '${pictures}')
}

const PUT = `
  // Puts nodes where a slot stands. Where two texts meet they become one, as in a page that is read.
  const put = (place, nodes) => {
    const around = place.parentNode, start = place.previousSibling, end = place.nextSibling?.nextSibling
    place.replaceWith(...nodes)
    for (let node = start ?? around.firstChild; node && node !== end;) {
      const next = node.nextSibling
      if (node.nodeType !== Node.TEXT_NODE || next?.nodeType !== Node.TEXT_NODE) node = next
      else { node.appendData(next.data); next.remove() }
    }
  }`

/** `anyPicture`: the name of a picture is filled in. `anyAddress`: an address is. */
const fills = (anyPicture: boolean, anyAddress: boolean) => `
      // {name} stands for the attribute of that name, and {name=words} has words for when there is none.
      const say = text => text.replace(${HOLE}, (_, name, otherwise = '') => this.getAttribute(name) ?? otherwise)
      const nodes = document.createTreeWalker(drawn, NodeFilter.SHOW_ELEMENT | NodeFilter.SHOW_TEXT)
      while (nodes.nextNode()) {
        const node = nodes.currentNode
        if (node instanceof Element) for (const attribute of [...node.attributes]) {
          const said = say(attribute.value)${anyPicture ? `.replace(${ASSET}, (asset, name) => files.has(name) ? pictures + files.get(name) : asset)` : ''}, only = ${ONE_HOLE}.exec(attribute.value)?.[1]
          // What only one name fills goes when there is no such attribute${anyAddress ? ', and so does an address that would run' : ''}. An empty one is there, as where a box is ticked.
          if ((only && !this.hasAttribute(only))${anyAddress ? ` || (/^(${[...ADDRESSES].join('|')})$/.test(attribute.localName) && ${RUNS}.test(said.replace(/[\\t\\n\\r]/g, '')))` : ''}) node.removeAttribute(attribute.name)
          else attribute.value = said
        }
        // A brace in a style is none of these.
        else if (node.parentNode.localName !== 'style') node.data = say(node.data)
      }`

/** `inner` are the parts that a slot of this one stands in. */
const slotted = (inner: readonly string[]) => `
      // Capture initial light DOM slot inputs once (plus an unbuilt clone for repeated slots) so attribute rerenders never clone already-built custom elements or re-wrap rendered output.
      const given = this[GIVEN] ??= [...this.childNodes].flatMap(node => {
        // A slot here is one of a part around this one, and holds what was given there.
        const to = node.slot ?? '', keep = one => ({ node: one, copy: one.cloneNode(true), to })
        return node instanceof HTMLSlotElement ? [...node.childNodes].map(keep) : [keep(node)]
      })
      // Space alone, such as the end of a line between two tags, is nothing that is given.
      const says = ({ node }) => node instanceof Element || (node instanceof Text && /[^ \\t\\n\\r\\f]/.test(node.data))
      // Elements keep their identity in the first slot of their name; repeated slots and non-elements clone from the unbuilt snapshot so neither built DOM nor text merging corrupts rerenders.
      const names = new Set()
      const places = [...drawn.querySelectorAll('slot')].map(slot => {
        const all = given.filter(({ to }) => to === slot.name), again = names.has(slot.name)
        names.add(slot.name)
        const inside = all.some(says) ? all.map(({ node, copy }) => (node instanceof Element && !again ? node : copy.cloneNode(true))) : []
        for (const node of inside) if (node instanceof Element) node.removeAttribute('slot')
        return { slot, content: inside.length ? inside : [...slot.childNodes] }
      })
      for (const { slot, content } of places) {${inner.length ? `
        // One that stands in another part hands on what it was given, and says there where that goes.
        if (slot.parentElement?.matches('${inner.join(',')}')) slot.replaceChildren(...content)
        else put(slot, content)` : `
        put(slot, content)`}
      }`

/** `design` is what the part belongs to, such as "slow-bread 1.0.0", and `pictures` has the file of every asset. */
export function elementFile(component: Component, components: Components, design: string, pictures: ReadonlyMap<string, string>): string {
  const { name, about, css, tree, holes, slots, needs } = component, markup = markupOf(component, pictures), named = [...slots].filter(Boolean)
  const nodes = [...nodesOf(tree)], filled = nodes.flatMap(n => (isElement(n) ? n.attrs.filter(a => hasHole(a.value)) : [])), anyPicture = filled.some(a => ANY_PICTURE.test(a.value))
  const inner = new Set(nodes.flatMap(n => (slotOf(n) !== undefined && 'parentNode' in n && n.parentNode && partAt(components, n.parentNode)?.name) || []))
  const takers = [...components.values()].filter(c => c.element && c.slots.size).map(c => c.name), hasPictures = markup.includes('${pictures}') || anyPicture
  const symbols = ['BUILT = Symbol.for(\'design.built\')', ...(holes.size ? ['DIRTY = Symbol.for(\'design.dirty\')'] : []), ...(slots.size ? ['GIVEN = Symbol.for(\'design.given\')'] : [])]
  return `// ${onOneLine(`${elementOf(component, picture => { const file = pictures.get(picture); return file && `../pictures/${file}` })} is a part of ${design}.`)}${about.map(say => `
// ${onOneLine(say)}`).join('')}${named.length ? `
// ${onOneLine(`What stands inside it goes where the part has a place for it: ${named.map(s => `slot="${s}"`).join(', ')}${slots.has('') ? ', and the rest without a word' : ''}.`)}` : ''}
// A page loads components/${name}.js with "defer"${css ? ` and links components/${name}.css` : ''}.${needs.size ? ` It needs ${[...needs].join(', ')} as well.` : ''}${hasPictures ? `
// Its pictures are in ../pictures/ from here. Where another module imports it, they are looked for from the page.` : ''}
{
  const ${symbols.join(', ')}${hasPictures ? `
  // A module is not told which script it is.
  const script = document.currentScript ?? document.querySelector('script[src$="/${name}.js"]')
  const pictures = new URL('../pictures/', script?.src || document.baseURI).href.replace(/['()&]/g, c => \`%\${c.charCodeAt(0).toString(16)}\`)` : ''}${anyPicture ? `
  const files = new Map(${JSON.stringify([...pictures])})` : ''}
  const template = document.createElement('template')
  template.innerHTML = \`${markup}\`${slots.size ? `\n${PUT}` : ''}

  customElements.define('${name}', class extends HTMLElement {${holes.size ? `
    static observedAttributes = ${JSON.stringify([...holes.keys()])}
` : ''}
    connectedCallback() {
      if (this[BUILT]${holes.size ? ' && !this[DIRTY]' : ''}) return
      // The parser hands an element over before it has read what stands inside it.
      if (document.readyState === 'loading') document.addEventListener('DOMContentLoaded', () => { if (!this[BUILT]${holes.size ? ' || this[DIRTY]' : ''}) this.build() }, { once: true })
      else this.build()
    }${holes.size ? `

    attributeChangedCallback(_name, was, is) {
      if (was === is || !this[BUILT]) return
      if (this.isConnected) this.build()
      else this[DIRTY] = true
    }` : ''}

    build() {
      if (!this.isConnected) return${takers.length ? `
      // What is given to another part is built once that outer part has placed it.
      for (let p = this.parentElement; p; p = p.parentElement) if (p.matches('${takers.join(',')}') && !p[BUILT]) return` : ''}
      const drawn = template.content.cloneNode(true)${holes.size ? fills(anyPicture, filled.some(a => ADDRESSES.has(a.name))) : ''}${slots.size ? slotted([...inner]) : ''}
      // Keep the host element in place so VDOM frameworks can reconcile it without losing the node.
      if (!this.style.display) this.style.display = 'contents'
      this[BUILT] = true${holes.size ? '\n      this[DIRTY] = false' : ''}
      this.replaceChildren(...drawn.childNodes)
    }
  })
}
`
}
