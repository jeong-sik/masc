// The elements that a selector finds, for whoever names a place by one and not
// by its mark. Runs inside the page.

export interface Found {
  /** The marks of those that are drawn, in their order. */
  readonly marks: readonly string[]
  /** How many there are, drawn or not. */
  readonly all: number
}

/** Null for a text that is no selector. */
export function find(selector: string, mark: string): Found | null {
  let all: Element[]
  try { all = [...document.querySelectorAll(selector)] } catch (problem) {
    if (problem instanceof DOMException && problem.name === 'SyntaxError') return null
    throw problem
  }
  // The shapes of an svg have no marks, so it stands for them.
  const marks = all.flatMap(e => (e.getClientRects().length ? e.closest(`[${mark}]`)?.getAttribute(mark) ?? [] : []))
  return { marks: [...new Set(marks)], all: all.length }
}
