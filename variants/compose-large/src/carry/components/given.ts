// What stands inside the element of a part, as the script of that element deals
// with it: each node goes to the slot that it names. A framework that gave it
// changes it and takes it away again, and knows nothing of where it went.

/** Where a node goes in the element of another part, when this one hands it on. That is not for the node to say, and a text cannot. */
const HELPS = `

  // Says of a node that one part hands on to another which slot it goes to there.
  const TO = Symbol.for('design.to')
  // Space alone, such as the end of a line between two tags, is nothing that is given.
  const says = node => node instanceof Element || (node instanceof Text && /[^ \\t\\n\\r\\f]/.test(node.data))`

const HOLDS = `
    #slots = new Map()
    #places = []
    #given = []
    #watch = new MutationObserver(() => this.#share())`

/** `inner` finds the parts that a slot of this one stands in, where there are any. */
const finds = (inner: string) => `
      // What is given goes to the first slot of its name, and a copy to each after that.
      const names = new Set()
      for (const slot of drawn.querySelectorAll('slot')) {
        this.#slots.set(slot, { again: names.has(slot.name), otherwise: [...slot.childNodes] })
        names.add(slot.name)
      }
      // A comment stands where a slot was. A slot right inside another one is among the words of that.
      for (const slot of this.#slots.keys()) if (!this.#slots.has(slot.parentNode)) {
        const end = document.createComment('')
        this.#places.push({ slot, end, shown: []${inner ? `, inner: slot.parentElement?.matches('${inner}') ? slot.parentElement : undefined` : ''} })
        slot.replaceWith(end)
      }
      this.#given = [...this.childNodes].map(node => this.#take(node))
      if (givesWay) for (const one of this.#given) { one.to ??= one.node.slot ?? ''; one.node.removeAttribute?.('slot') }
      this.#share()`

const leaves = (inner: string) => `
        this.#watch.disconnect()
        for (const { end${inner ? ', inner' : ''} } of this.#places) { ${inner ? 'if (!inner) ' : ''}around.add(end.parentNode); end.remove() }
        this.#places = []`

const methods = (inner: string) => `

    #take(node) {
      const to = node[TO]
      delete node[TO]
      this.#watch.observe(node, { attributes: true, characterData: true, childList: true, subtree: true })
      return { node, to }
    }

    // What stands in the place of a slot: what is given for it, or its own words where that is nothing.
    #in(slot) {
      const { again, otherwise } = this.#slots.get(slot), given = this.#given.filter(({ node, to }) => (to ?? node.slot ?? '') === slot.name).map(({ node }) => node)
      if (!given.some(says)) return otherwise.flatMap(node => (this.#slots.has(node) ? this.#in(node) : node))
      return again ? given.map(node => node.cloneNode(true)) : given
    }

    // Brings every place up to date. What stays there is not touched, so a field keeps what somebody types into it.
    #share() {
      const now = this.#places.map(({ slot }) => this.#in(slot))
      for (const [i, { shown${inner ? ', inner' : ''} }] of this.#places.entries()) {
        const stays = new Set(now[i])
        for (const node of shown) if (!stays.has(node)) ${inner ? '{ if (inner) inner.removeChild(node); else node.remove() }' : 'node.remove()'}
      }
      for (const [i, place] of this.#places.entries()) {
        const was = new Set(place.shown)
        let next = place.end
        for (const node of now[i].toReversed()) {
          if (!was.has(node)) ${inner ? `{
            if (place.inner) { node[TO] = place.slot.slot; place.inner.insertBefore(node, next) }
            else next.before(node)
          }` : 'next.before(node)'}
          next = node
        }
        place.shown = now[i]
      }
    }

    // These mean what is given to the element, wherever it stands now.
    insertBefore(node, before) {
      if (this.#given.some(one => one.node === node)) this.removeChild(node)
      const at = before ? this.#given.findIndex(one => one.node === before) : this.#given.length
      if (!this.#places.length || at < 0) return super.insertBefore(node, before)
      const nodes = node instanceof DocumentFragment ? [...node.childNodes] : [node]
      for (const one of nodes) one.remove()
      this.#given.splice(at, 0, ...nodes.map(one => this.#take(one)))
      this.#share()
      return node
    }

    appendChild(node) { return this.insertBefore(node, null) }

    removeChild(node) {
      const at = this.#given.findIndex(one => one.node === node)
      if (at < 0) return super.removeChild(node)
      this.#given.splice(at, 1)
      this.#share()
      return node
    }

    get textContent() { return super.textContent }
    set textContent(text) {
      if (!this.#places.length) super.textContent = text
      else {
        this.#given = text ? [this.#take(document.createTextNode(text))] : []
        this.#share()
      }
    }`

/** The pieces of the script by where they stand in it. */
export const givenCode = (inner: readonly string[]): { readonly helps: string; readonly holds: string; readonly finds: string; readonly leaves: string; readonly methods: string } => {
  const names = inner.join(',')
  return { helps: HELPS, holds: HOLDS, finds: finds(names), leaves: leaves(names), methods: methods(names) }
}
