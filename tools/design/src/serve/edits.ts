// The edits of a draft, in the words of the protocol.
import { type Edit, edit } from '../nodes.ts'
import type { Answers, SheetEdit } from '../protocol.ts'
import { refuse } from './refused.ts'

export function edited(sheet: string, parts: readonly { readonly name: string; readonly text: string }[], edits: readonly SheetEdit[]): Answers['edit'] {
  const texts = new Map(parts.map(p => [p.name, p.text])), own: Edit[] = []
  for (const e of edits) {
    if ('put' in e) own.push({ kind: 'put', html: e.put, where: e.where, of: e.of })
    else if ('move' in e) own.push({ kind: 'move', mark: e.move, where: e.where, of: e.of })
    else if ('remove' in e) own.push({ kind: 'remove', mark: e.remove })
    else {
      const part = e.in === undefined ? undefined : texts.get(e.in)
      if (part === undefined) own.push({ kind: 'swap', in: e.in, old: e.old, new: e.new })
      else {
        const done = edit(part, [{ kind: 'swap', in: undefined, old: e.old, new: e.new }])
        if (!done.ok) return refuse('not_applied', `${e.in}: ${done.why}`)
        texts.set(e.in!, done.source)
      }
    }
  }
  const done = edit(sheet, own)
  if (!done.ok) return refuse('not_applied', `change ${done.edit + 1}: ${done.why}`)
  return { sheet: done.source, parts: [...texts].map(([name, text]) => ({ name, text })), marks: done.marks, edited: done.edited }
}
