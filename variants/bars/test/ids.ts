// Elements of a sheet by the ids that a test wrote, where the engine tells of them by their marks.
import { elements } from '../src/nodes.ts'

export function idsIn(html: string) {
  const ids = new Map(elements(html).flatMap(({ mark, from, to }): (readonly [string, string])[] => { const id = /^<[^>]*? id="([^"]+)"/.exec(html.slice(from, to))?.[1]; return id ? [[mark, id]] : [] }))
  return { idOf: (mark = 'the page') => ids.get(mark) ?? mark, markOf: (id: string) => [...ids].find(([, one]) => one === id)![0] }
}
