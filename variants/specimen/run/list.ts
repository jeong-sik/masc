// The foundations that are drawn, each read whole, or the reason why not.
import { readdirSync, readFileSync } from 'node:fs'
import { basename, join } from 'node:path'
import type { Decided } from '../src/carry/decided.ts'
import { needs, readFoundation } from '../src/foundation.ts'
import { orderOf } from '../src/order.ts'
import { settle } from '../src/values.ts'

export function givenAt(folder: string): Map<string, Decided> {
  return new Map(readdirSync(folder).filter(f => f.endsWith('.txt')).sort().map((file): [string, Decided] => {
    const read = readFoundation(readFileSync(join(folder, file), 'utf8'))
    if (!read.ok) throw new Error(`${file}: ${read.problems.map(p => `line ${p.line}: ${p.why}`).join('; ')}`)
    const order = orderOf(needs(read.value))
    if (order.kind !== 'ordered') throw new Error(`${file}: ${JSON.stringify(order)}`)
    const settled = settle(read.value, order.names)
    if (!settled.ok) throw new Error(`${file}: ${settled.problems.map(p => `line ${p.line}: ${p.why}`).join('; ')}`)
    return [basename(file, '.txt'), { read: read.value, values: settled.value }]
  }))
}
