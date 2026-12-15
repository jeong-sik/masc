import { parseTree, visit, type Node } from 'jsonc-parser'

// The browser's number parser rounds 64-bit IDs. Read integer tokens from the
// original text, leaving strings and ordinary JSON numbers alone.
export function parseDisplayJson(source: string, options?: { rejectDuplicates?: boolean }): unknown {
  const parsed: unknown = JSON.parse(source)
  if (!options?.rejectDuplicates && !/\d{16}/.test(source)) return parsed

  function read(node: Node): unknown {
    if (node.type === 'array') return node.children!.map(read)
    if (node.type === 'object') {
      const fields = Object.fromEntries(node.children!.map(property => {
        const [key, value] = property.children!
        return [key!.value, read(value!)]
      }))
      if (options?.rejectDuplicates && Object.keys(fields).length !== node.children!.length) {
        throw new Error('중복된 JSON 항목이 있습니다.')
      }
      return fields
    }
    if (node.type === 'number' && !Number.isSafeInteger(node.value)) {
      const literal = source.slice(node.offset, node.offset + node.length)
      if (/^-?\d+$/.test(literal)) return BigInt(literal)
    }
    return node.value
  }
  return read(parseTree(source)!)
}

// Quote bigints while formatting, then restore only the exact paths which
// still contain a bigint after masking. Digit strings must stay quoted.
export function formatDisplayJson(value: unknown): string {
  let hasBigInt = false
  const formatted = JSON.stringify(value, (_key, item: unknown) => {
    if (typeof item !== 'bigint') return item
    hasBigInt = true
    return String(item)
  }, 2)
  if (!hasBigInt) return formatted
  const parts: string[] = []
  let start = 0
  visit(formatted, {
    onLiteralValue(text, offset, length, _line, _column, path) {
      if (typeof text !== 'string' || !/^-?\d+$/.test(text)) return
      let item = value
      for (const key of path()) {
        if (!item || typeof item !== 'object' || !Object.hasOwn(item, key)) return
        item = (item as Record<string, unknown>)[key]
      }
      if (typeof item === 'bigint') {
        parts.push(formatted.slice(start, offset), text)
        start = offset + length
      }
    },
  })
  parts.push(formatted.slice(start))
  return parts.join('')
}
