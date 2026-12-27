/** Elements that belong to a key: made once, changed in place, gone with their key. */

export interface Keyed<T> { readonly sync: (items: readonly T[]) => void; readonly each: (visit: (item: T, element: HTMLElement) => void) => void }

export function keyed<T>(parent: HTMLElement, keyOf: (item: T) => string, make: (item: T) => HTMLElement, set: (item: T, element: HTMLElement) => void): Keyed<T> {
  const made = new Map<string, { item: T; readonly element: HTMLElement }>()
  return {
    sync(items) {
      const kept = new Set<string>()
      for (const item of items) {
        const key = keyOf(item)
        kept.add(key)
        let entry = made.get(key)
        if (entry === undefined) {
          entry = { item, element: make(item) }
          made.set(key, entry)
          parent.append(entry.element)
        }
        entry.item = item
        set(item, entry.element)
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

export function at(element: HTMLElement, x: number, y: number): void {
  element.style.transform = `translate(${Math.round(x * 2) / 2}px, ${Math.round(y * 2) / 2}px)`
}
