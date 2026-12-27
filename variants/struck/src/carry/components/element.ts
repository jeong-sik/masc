// A custom element for each part, which a page takes as it is: no framework and
// no build. It gives way to what the part draws, as in a drawing, so that the
// styles of the page (`ul > li`, `:first-child`) mean the same there.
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
  // Puts nodes where one stands. Where two texts meet they become one, as in a page that is read.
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
      const given = [...this.childNodes].flatMap(node => {
        // A slot here is one of a part around this one, and holds what was given there.
        const to = node.slot ?? ''
        return node instanceof HTMLSlotElement ? [...node.childNodes].map(one => ({ node: one, to })) : [{ node, to }]
      })
      // Space alone, such as the end of a line between two tags, is nothing that is given.
      const says = ({ node }) => node instanceof Element || (node instanceof Text && /[^ \\t\\n\\r\\f]/.test(node.data))
      // The content itself goes to the first slot of its name, and a copy to each after that. All of it is
      // shared out before any is put in, where its words become one with those of the part beside them.
      const names = new Set()
      const places = [...drawn.querySelectorAll('slot')].map(slot => {
        const all = given.filter(({ to }) => to === slot.name), again = names.has(slot.name)
        names.add(slot.name)
        const inside = all.some(says) ? all.map(({ node }) => (again ? node.cloneNode(true) : node)) : []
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
  return `// ${onOneLine(`${elementOf(component, picture => { const file = pictures.get(picture); return file && `../pictures/${file}` })} is a part of ${design}.`)}${about.map(say => `
// ${onOneLine(say)}`).join('')}${named.length ? `
// ${onOneLine(`What stands inside it goes where the part has a place for it: ${named.map(s => `slot="${s}"`).join(', ')}${slots.has('') ? ', and the rest without a word' : ''}.`)}` : ''}
// A page loads components/${name}.js with "defer"${css ? ` and links components/${name}.css` : ''}.${needs.size ? ` It needs ${[...needs].join(', ')} as well.` : ''}${hasPictures ? `
// Its pictures are in ../pictures/ from here. Where another module imports it, they are looked for from the page.` : ''}
{${hasPictures ? `
  // A module is not told which script it is.
  const script = document.currentScript ?? document.querySelector('script[src$="/${name}.js"]')
  const pictures = new URL('../pictures/', script?.src || document.baseURI).href.replace(/['()&]/g, c => \`%\${c.charCodeAt(0).toString(16)}\`)` : ''}${anyPicture ? `
  const files = new Map(${JSON.stringify([...pictures])})` : ''}
  const template = document.createElement('template')
  template.innerHTML = \`${markup}\`
${PUT}

  customElements.define('${name}', class extends HTMLElement {
    connectedCallback() {
      // The parser hands an element over before it has read what stands inside it.
      if (document.readyState === 'loading') document.addEventListener('DOMContentLoaded', () => this.build(), { once: true })
      else this.build()
    }

    build() {${takers.length ? `
      // What is given to another part is built when that part has put it in its place.
      if (!this.isConnected || this.parentElement?.closest('${takers.join(',')}')) return` : `
      if (!this.isConnected) return`}
      const drawn = template.content.cloneNode(true)${holes.size ? fills(anyPicture, filled.some(a => ADDRESSES.has(a.name))) : ''}${slots.size ? slotted([...inner]) : ''}
      put(this, [...drawn.childNodes])
    }
  })
}
`
}
