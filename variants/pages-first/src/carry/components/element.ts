// A custom element for each part, which a page takes as it is: no framework and
// no build. It stays where it was put, and what stands inside it can come and go
// by the calls that React makes. In sheet.html it gives way to what the part
// draws, as in a drawing, so that the styles of the page (`ul > li`,
// `:first-child`) mean the same there.
import { HOLE, ONE_HOLE, slotOf } from '../../built.ts'
import { ASSET, picture } from '../../compose.ts'
import { ADDRESSES, RUNS } from '../../still.ts'
import { isElement, nodesOf, partOf, written } from '../../tree.ts'
import { givenCode } from './given.ts'
import { ANY_PICTURE, type Component, type Components, elementOf, hasHole, pagesAmong, partAt, scopeRootOf } from './part.ts'

/** Stands on the script of an element that gives way. */
export const GIVES_WAY = 'data-gives-way'
/** Stands on an element that holds what its part draws. A copy of it holds that too, and has nothing left to draw. */
const DRAWN = 'data-drawn'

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

const FINDS_HOLES = `
      const nodes = document.createTreeWalker(drawn, NodeFilter.SHOW_ELEMENT | NodeFilter.SHOW_TEXT)
      while (nodes.nextNode()) for (const at of nodes.currentNode.attributes ?? [nodes.currentNode]) {
        // A brace in a style is none of these.
        if (at.nodeValue.search(${HOLE}) >= 0 && at.parentNode?.localName !== 'style') this.#holes.push({ at, holder: at.ownerElement, text: at.nodeValue })
      }
      this.#fill()`

/** `anyPicture`: the name of a picture is filled in. `anyAddress`: an address is. */
const fills = (anyPicture: boolean, anyAddress: boolean) => `

    attributeChangedCallback() { this.#fill() }

    // {name} stands for the attribute of that name, and {name=words} has words for when there is none.
    #fill() {
      for (const { at, holder, text } of this.#holes) {
        const said = text.replace(${HOLE}, (_, name, otherwise = '') => this.getAttribute(name) ?? otherwise)${anyPicture ? `.replace(${ASSET}, (asset, name) => files.has(name) ? pictures + files.get(name) : asset)` : ''}, only = ${ONE_HOLE}.exec(text)?.[1]
        // What only one name fills goes when there is no such attribute${anyAddress ? ', and so does an address that would run' : ''}. An empty one is there, as where a box is ticked.
        if (holder && (only && !this.hasAttribute(only)${anyAddress ? ` || /^(${[...ADDRESSES].join('|')})$/.test(at.localName) && ${RUNS}.test(said.replace(/[\\t\\n\\r]/g, ''))` : ''})) holder.removeAttribute(at.name)
        else {
          // A picture would be loaded again for the same address.
          if (at.nodeValue !== said) at.nodeValue = said
          if (holder && !at.ownerElement) holder.setAttributeNode(at)
        }
      }
    }`

/** `design` is what the part belongs to, such as "slow-bread 1.0.0", and `pictures` has the file of every asset. */
export function elementFile(component: Component, components: Components, design: string, pictures: ReadonlyMap<string, string>): string {
  const { name, about, css, tree, holes, slots, needs } = component, markup = markupOf(component, pictures), named = [...slots].filter(Boolean), hasScope = css !== '' && scopeRootOf(component, components) !== undefined
  const nodes = [...nodesOf(tree)], filled = nodes.flatMap(n => (isElement(n) ? n.attrs.filter(a => hasHole(a.value)) : [])), anyPicture = filled.some(a => ANY_PICTURE.test(a.value))
  const inner = new Set(nodes.flatMap(n => (slotOf(n) !== undefined && 'parentNode' in n && n.parentNode && partAt(components, n.parentNode)?.name) || []))
  const takers = [...components.values()].filter(c => c.element && c.slots.size).map(c => c.name), hasPictures = markup.includes('${pictures}') || anyPicture, given = slots.size ? givenCode([...inner]) : undefined
  return `// ${onOneLine(`${elementOf(component, picture => { const file = pictures.get(picture); return file && `../pictures/${file}` })} is a part of ${design}.`)}${about.map(say => `
// ${onOneLine(say)}`).join('')}${named.length ? `
// ${onOneLine(`What stands inside it goes where the part has a place for it: ${named.map(s => `slot="${s}"`).join(', ')}${slots.has('') ? ', and the rest without a word' : ''}.`)}` : ''}
// A page loads components/${name}.js with "defer"${css ? ` and links components/${name}.${hasScope ? 'scoped.' : ''}css` : ''}.${needs.size ? ` It needs ${[...needs].join(', ')} as well.` : ''}
// With ${GIVES_WAY} on its script${pagesAmong(components).length ? ', as in sheet.html,' : ''} what the part draws takes the place of the element${hasScope ? `, and components/${name}.css goes with it` : ''}.${hasPictures ? `
// Its pictures are in ../pictures/ from here. Where another module imports it, they are looked for from the page.` : ''}
{
  // A module is not told which script it is.
  const script = document.currentScript ?? document.querySelector('script[src$="/${name}.js"]'), givesWay = script?.hasAttribute('${GIVES_WAY}')${hasPictures ? `
  const pictures = new URL('../pictures/', script?.src || document.baseURI).href.replace(/['()&]/g, c => \`%\${c.charCodeAt(0).toString(16)}\`)` : ''}${anyPicture ? `
  const files = new Map(${JSON.stringify([...pictures])})` : ''}
  const template = document.createElement('template')
  template.innerHTML = \`${markup}\`
  // The element itself has no box. Whatever a site says of its display wins over this.
  const style = new CSSStyleSheet()
  style.replaceSync(':where(${name}:not([hidden])) { display: contents }')
  document.adoptedStyleSheets.push(style)${given?.helps ?? ''}

  customElements.define('${name}', class extends HTMLElement {${holes.size ? `
    static observedAttributes = ${JSON.stringify([...holes.keys()])}
    #holes = []` : ''}${given?.holds ?? ''}${holes.size || given ? '\n' : ''}
    connectedCallback() {
      // The parser hands an element over before it has read what stands inside it.
      if (document.readyState === 'loading') document.addEventListener('DOMContentLoaded', () => this.#draw(), { once: true })
      else this.#draw()
    }

    #draw() {
      if (!this.isConnected || this.hasAttribute('${DRAWN}')) return${takers.length ? `
      // What is given to another part is drawn when that part has put it in its place.
      if (this.parentElement?.closest(':is(${takers.join(',')}):not([${DRAWN}])')) return` : ''}
      this.setAttribute('${DRAWN}', '')
      const drawn = template.content.cloneNode(true)${holes.size ? FINDS_HOLES : ''}${given?.finds ?? ''}
      if (!givesWay) this.replaceChildren(drawn)
      else {
        // Nothing of the element is left. Where two texts meet they become one, as in a page that is read.
        const { previousSibling: before, nextSibling: after } = this, around = new Set([drawn])${holes.size ? `
        this.#holes = []` : ''}${given?.leaves ?? ''}
        if (before instanceof Text) drawn.prepend(before)
        if (after instanceof Text) drawn.append(after)
        for (const one of around) for (const node of [...one.childNodes]) if (node instanceof Text && node.previousSibling instanceof Text) {
          node.previousSibling.appendData(node.data)
          node.remove()
        }
        this.replaceWith(drawn)
      }
    }${holes.size ? fills(anyPicture, filled.some(a => ADDRESSES.has(a.name))) : ''}${given?.methods ?? ''}
  })
}
`
}
