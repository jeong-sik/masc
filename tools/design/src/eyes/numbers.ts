// What the styles write before and after an element, and before a thing of a
// list. A browser tells only that `counter(step)` stands there, not what that
// came to, so it is counted here. Runs inside the page, so it holds everything
// it uses.

/** `left` is what stands there and is no words, such as a picture. */
export interface Written { readonly text: string; readonly left: string }
export interface Numbers {
  /** Every element, and what is written beside it, in the order of the page. */
  readonly meet: (s: CSSStyleDeclaration) => void
  /** What begins to count in there ends with it. */
  readonly inside: <T>(work: () => T) => T
  /** What is counted in there counts for nothing else. */
  readonly aside: <T>(work: () => T) => T
  readonly written: (e: Element, content: string) => Written
  /** What stands before a thing of a list whose styles do not write that themselves, where that is words. */
  readonly point: (e: Element, style: string) => Written & { readonly literal: boolean }
}

export function openNumbers(): Numbers {
  const counts = new Map<string, number[]>(), QUOTED = /^"((?:[^"\\]|\\.)*)"$/, LETTERS = 26
  const allOf = (name: string): number[] => { const all = counts.get(name) ?? []; counts.set(name, all); return all }
  const lengths = () => new Map([...counts].map(([name, all]) => [name, all.length]))
  const told = (value: string) => [...value.matchAll(/(\S+) (-?\d+)/g)].map(([, name = '', n]) => ({ all: allOf(name), name, n: Number(n) }))
  let before = lengths()

  const plain = (text: string) => text.replace(/\\(?:([\da-f]{1,6}) ?|(.))/gi, (_, code: string | undefined, one: string) => (code === undefined ? one : String.fromCodePoint(parseInt(code, 16))))
  const numbered = (n: number, style: string): string | undefined => {
    if (style === 'decimal') return `${n}`
    if (style === 'decimal-leading-zero') return `${n < 0 ? '-' : ''}${`${Math.abs(n)}`.padStart(2, '0')}`
    const [, size] = /^(lower|upper)-(?:alpha|latin)$/.exec(style) ?? []
    if (size === undefined || n < 1) return undefined
    let text = ''
    for (let left = n; left > 0; left = Math.floor((left - 1) / LETTERS)) text = String.fromCharCode((size === 'lower' ? 97 : 65) + ((left - 1) % LETTERS)) + text
    return text
  }
  const written = (e: Element, content: string): Written => {
    let text = '', left = ''
    for (const [all, string, name, between, style = 'decimal', attribute] of content.matchAll(/"((?:[^"\\]|\\.)*)"|counters?\(([^\s,)]+)(?:, "((?:[^"\\]|\\.)*)")?(?:, ([\w-]+))?\)|attr\(([\w-]+)\)|\S+/g)) {
      // What follows a stroke is said to whoever does not see the page.
      if (all === '/') break
      const values = name === undefined ? [] : counts.get(name) ?? [], numbers = (between === undefined ? [values.at(-1) ?? 0] : values).map(n => numbered(n, style))
      const is = string !== undefined ? plain(string) : attribute !== undefined ? e.getAttribute(attribute) ?? '' : name === undefined || numbers.includes(undefined) ? undefined : numbers.join(plain(between ?? ''))
      if (is === undefined) left = left ? `${left} ${all}` : all
      else text += is
    }
    return { text, left }
  }

  const nth = (e: Element): number => {
    const list = e.parentElement, all = [...(list?.children ?? [])].filter(one => getComputedStyle(one).display.includes('list-item')), i = all.indexOf(e)
    if (list instanceof HTMLOListElement && list.reversed) return (list.hasAttribute('start') ? list.start : all.length) - i
    const from = all.slice(0, i + 1).findLastIndex(one => one.hasAttribute('value'))
    return from < 0 ? (list instanceof HTMLOListElement ? list.start : 1) + i : Number(all[from]!.getAttribute('value')) + i - from
  }
  return {
    meet(s) {
      // One that began beside it, and not around it, begins again.
      for (const { all, name, n } of told(s.counterReset)) { if (all.length > (before.get(name) ?? 0)) all.pop(); all.push(n) }
      for (const { all, n } of told(s.counterIncrement)) all.push((all.pop() ?? 0) + n)
      for (const { all, n } of told(s.counterSet)) { all.pop(); all.push(n) }
    },
    inside(work) {
      const outer = before
      before = lengths()
      const came = work()
      for (const [name, all] of counts) all.length = Math.min(all.length, before.get(name) ?? 0)
      before = outer
      return came
    },
    aside(work) {
      const outer = before, was = [...counts].map(([name, all]): [string, number[]] => [name, [...all]])
      const came = work()
      counts.clear()
      for (const [name, all] of was) counts.set(name, all)
      before = outer
      return came
    },
    written,
    point(e, style) {
      const own = QUOTED.exec(style), number = own ? undefined : numbered(nth(e), style)
      if (own) return { text: plain(own[1]!), left: '', literal: true }
      return number === undefined ? { text: '', left: style, literal: false } : { text: `${number}. `, left: '', literal: false }
    },
  }
}
