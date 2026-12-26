// The foundations that are drawn, each read whole, or the reason why not.
import { readdirSync, readFileSync } from 'node:fs'
import { basename, join } from 'node:path'
import { type Foundation, needs, readFoundation } from '../src/foundation.ts'
import { orderOf } from '../src/order.ts'
import { settle, type Values } from '../src/values.ts'

export interface Given { readonly name: string; readonly foundation: Foundation; readonly values: Values }
export function givenAt(folder: string): Given[] {
  return readdirSync(folder).filter(f => f.endsWith('.txt')).sort().map(file => {
    const read = readFoundation(readFileSync(join(folder, file), 'utf8'))
    if (!read.ok) throw new Error(`${file}: ${read.problems.map(p => `line ${p.line}: ${p.why}`).join('; ')}`)
    const order = orderOf(needs(read.value))
    if (order.kind !== 'ordered') throw new Error(`${file}: ${JSON.stringify(order)}`)
    const settled = settle(read.value, order.names)
    if (!settled.ok) throw new Error(`${file}: ${settled.problems.map(p => `line ${p.line}: ${p.why}`).join('; ')}`)
    return { name: basename(file, '.txt'), foundation: read.value, values: settled.value }
  })
}
