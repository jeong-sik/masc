/** Elements that belong to a key: made once, changed in place, gone with their key. */

export interface Keyed<T> { readonly sync: (items: readonly T[]) => void; readonly each: (visit: (item: T, element: HTMLElement) => void) => void }

export function keyed<T>(parent: HTMLElement, keyOf: (item: T) => string, make: (item: T) => HTMLElement, set: (item: T, element: HTMLElement, previous: T | undefined) => void): Keyed<T> {
  const made = new Map<string, { item: T; readonly element: HTMLElement }>()
  return {
    sync(items) {
      const kept = new Set<string>()
      for (const item of items) {
        const key = keyOf(item)
        kept.add(key)
        let entry = made.get(key)
        const previous = entry?.item
        if (entry === undefined) {
          entry = { item, element: make(item) }
          made.set(key, entry)
          parent.append(entry.element)
        }
        entry.item = item
        set(item, entry.element, previous)
      }
      for (const [key, { element }] of made) if (!kept.has(key)) { element.remove(); made.delete(key) }
    },
    each(visit) { for (const { item, element } of made.values()) visit(item, element) },
  }
}

export function el(tag: string, className: string, ...children: (Node | string)[]): HTMLElement {
  const made = document.createElement(tag)
  made.className = className
  made.append(...children)
  return made
}

export function put(element: Element | null, text: string): void {
  if (element !== null && element.textContent !== text) element.textContent = text
}

export interface Caption {
  readonly text: string
  readonly x: number
  readonly y: number
  readonly refused: boolean
  readonly centered?: boolean
}

/** The stage clamps the translation against the rendered box, including wrapping and font changes. */
export function captionAt(element: HTMLElement, x: number, y: number, centered = false): void {
  element.style.setProperty('--caption-x', centered ? `calc(${x}px - 50%)` : `${x}px`)
  element.style.setProperty('--caption-y', `${y}px`)
}

export function caption(className: string) {
  const element = el('div', `flow-caption ${className}`)
  element.hidden = true
  function show(next: Caption | null): void {
    element.hidden = next === null
    if (next === null) return
    put(element, next.text)
    element.classList.toggle('refused', next.refused)
    captionAt(element, next.x, next.y, next.centered)
  }
  return { element, show }
}

export function at(element: HTMLElement, x: number, y: number): void {
  element.style.transform = `translate(${Math.round(x * 2) / 2}px, ${Math.round(y * 2) / 2}px)`
}
