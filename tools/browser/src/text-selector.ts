// CSS that also asks for text, in any place of a selector:
// `tr:has-text("Kim") button`. The ego lite that is installed takes it, and the
// SDK that is published takes it at the end only. The SDK finds elements with
// one call in the page, and scripts/bundle.ts has that call ask this file.
// Both functions are sent to the page as text, so they use nothing around them.

/** Elements that `css` and `texts` hold for, reached from those before them `by` a combinator. */
interface Step { by: string; css: string; texts: { exact: boolean; text: string }[] }

/** Each selector of a list as its steps. Undefined for one that asks for no text, or asks inside `:not()` or its like. */
export function readTextSelector(selector: string): Step[][] | undefined {
  const string = /"(?:[^"\\\n\r\f]|\\[^])*"|'(?:[^'\\\n\r\f]|\\[^])*'/.source
  const parts = new RegExp(`:(has-text|text-is)\\(\\s*(${string})\\s*\\)|(:(?:has-text|text-is)\\()|(?:${string}|\\\\[^])|(\\s*[>+~,]\\s*|\\s+)|([[(])|([\\])])|[^]`, 'g')
  const list: Step[][] = []
  let steps: Step[] = [], step: Step = { by: '', css: '', texts: [] }, depth = 0, asks = false
  const end = () => {
    if (step.css === '' && step.texts.length === 0) return false
    step.css ||= '*'
    // The browser itself goes through everything before the first text.
    const [first] = steps
    if (first !== undefined && steps.length === 1 && first.texts.length === 0) steps = [{ by: '', css: first.css + step.by + step.css, texts: step.texts }]
    else steps.push(step)
    return true
  }
  for (const [part, kind, quoted = '', unread, between, open, shut] of selector.trim().matchAll(parts)) {
    if (unread !== undefined || (kind !== undefined && depth > 0)) return undefined
    if (kind !== undefined) {
      asks = true
      step.texts.push({ exact: kind === 'text-is', text: quoted.slice(1, -1).replace(/\\(?:([0-9a-f]{1,6})\s?|(\r\n|[\n\r\f])|([^]))/gi, (_, hex?: string, line?: string, character?: string) => {
        if (hex === undefined) return line === undefined ? character ?? '' : ''
        const code = parseInt(hex, 16)
        return code === 0 || code > 0x10ffff ? '\ufffd' : String.fromCodePoint(code)
      }) })
    } else if (between !== undefined && depth === 0) {
      if (!end()) return undefined
      const by = between.trim()
      if (by === ',') { list.push(steps); steps = [] }
      step = { by: by === ',' ? '' : by || ' ', css: '', texts: [] }
    } else {
      if (open !== undefined) depth++
      if (shut !== undefined) depth--
      step.css += part
    }
  }
  if (depth !== 0 || !end()) return undefined
  list.push(steps)
  return asks ? list : undefined
}

function findByText(root: ParentNode, list: Step[][]): Element[] {
  const plain = (text: string) => text.replace(/[\u200b\u00ad]/g, '').replace(/\s+/g, ' ').trim()
  /** The whole text of a node, and each piece of its own that no element interrupts. */
  const read = (node: Node): { whole: string; own: string[] } => {
    if (node instanceof Element && (/^(script|noscript|style)$/i.test(node.tagName) || document.head?.contains(node))) return { whole: '', own: [] }
    if (node instanceof HTMLInputElement && (node.type === 'button' || node.type === 'submit')) return { whole: node.value, own: [node.value] }
    const own: string[] = []
    let whole = '', piece = ''
    const cut = () => { if (piece !== '') own.push(piece); piece = '' }
    for (const child of node.childNodes) {
      if (child instanceof Text) { whole += child.data; piece += child.data } else if (child instanceof Element) { cut(); whole += read(child).whole }
    }
    cut()
    if (node instanceof Element && node.shadowRoot) whole += read(node.shadowRoot).whole
    return { whole, own }
  }
  const says = (element: Element, texts: Step['texts']) => {
    if (texts.length === 0) return true
    const { whole, own } = read(element), all = plain(whole).toLowerCase(), pieces = own.map(plain)
    return texts.every(({ exact, text }) => exact ? pieces.includes(plain(text)) || (pieces.length === 0 && plain(text) === '') : all.includes(plain(text).toLowerCase()))
  }
  const found = new Set<Element>()
  for (const steps of list) {
    let from: Set<Element> | undefined
    for (const { by, css, texts } of steps) {
      const asked = new Set<Element>(), next = new Set<Element>()
      const take = (elements: Iterable<Element>) => { for (const element of elements) if (!asked.has(element)) { asked.add(element); if (says(element, texts)) next.add(element) } }
      if (from === undefined) take(root.querySelectorAll(css))
      else for (const element of from) {
        if (by === ' ') take(element.querySelectorAll(css))
        else if (by === '>') take([...element.children].filter(child => child.matches(css)))
        else for (let beside = element.nextElementSibling; beside !== null; beside = by === '+' ? null : beside.nextElementSibling) if (beside.matches(css)) take([beside])
      }
      from = next
    }
    for (const element of from ?? []) found.add(element)
  }
  return [...found].sort((one, two) => one.compareDocumentPosition(two) & Node.DOCUMENT_POSITION_FOLLOWING ? -1 : 1)
}

/** What the page calls in place of `root.querySelectorAll(selector)`. */
export const QUERY = `((root, selector) => { const list = (${readTextSelector.toString()})(selector); return list === undefined ? root.querySelectorAll(selector) : (${findByText.toString()})(root, list) })`
