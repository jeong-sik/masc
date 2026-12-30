// Turns Playwright's accessibility snapshot into the text of the contract. An
// element that can be acted on starts with its ref and a locator:
//   - @22 role:button[name="Save"]
import { refNumber } from './selectors.ts'

interface Line { depth: number; text: string; box: Box | undefined; frame: boolean; children: Line[] }
interface Box { x: number; y: number; width: number; height: number }

const ENTRY = /^([a-zA-Z]+)(?: ("(?:[^"\\]|\\.)*"))?((?: \[[^\]]*\])*)(:?[\s\S]*)$/

function read(raw: string): Line {
  const depth = raw.length - raw.trimStart().length
  let body = raw.slice(depth).replace(/^- /, '')
  // YAML puts a key that holds a colon or a quote between single quotes.
  const quoted = /^'((?:[^']|'')*)'(:?[\s\S]*)$/.exec(body)
  if (quoted) body = (quoted[1] ?? '').replaceAll("''", "'") + (quoted[2] ?? '')
  const [, role, name, marks = '', rest = ''] = ENTRY.exec(body) ?? []
  const box = /\[box=(-?[\d.]+),(-?[\d.]+),(-?[\d.]+),(-?[\d.]+)\]/.exec(marks)?.slice(1).map(Number)
  const [x, y, width, height] = box ?? []
  const ref = /\[ref=([a-z0-9]+)\]/.exec(marks)?.[1]
  const number = ref === undefined ? undefined : refNumber(ref)
  const kept = marks.replace(/ \[(?:ref|box)=[^\]]*\]/g, '')
  const text = role === undefined || role === 'text' ? body
    : number === undefined ? `${role}${name === undefined ? '' : ` ${name}`}${kept}${rest}`
    : `@${number} role:${role}${name === undefined ? '' : `[name=${name}]`}${kept}${rest}`
  return {
    depth, text, frame: role === 'iframe', children: [],
    box: x === undefined || y === undefined || width === undefined || height === undefined ? undefined : { x, y, width, height },
  }
}

export function contractSnapshot(yaml: string, view?: { width: number; height: number }): string {
  const top: Line[] = [], open: Line[] = []
  for (const raw of yaml.split('\n')) {
    if (raw.trim() === '') continue
    const line = read(raw)
    while (open.length > 0 && (open.at(-1)?.depth ?? 0) >= line.depth) open.pop()
    ;(open.at(-1)?.children ?? top).push(line)
    open.push(line)
  }
  const seen = ({ x, y, width, height }: Box) => view !== undefined && width > 0 && height > 0 && x < view.width && y < view.height && x + width > 0 && y + height > 0
  /** What is in sight, or holds something that is. Boxes in a frame are its own, so all of a frame in sight counts. */
  const visible = (line: Line, whole: boolean): Line | undefined => {
    if (whole || view === undefined) return line
    const here = line.box !== undefined && seen(line.box)
    if (line.frame) return here ? line : undefined
    const boxed = line.children.map(child => child.box === undefined && child.children.length === 0 ? child : visible(child, false))
    const children = boxed.filter(child => child !== undefined)
    // Text and addresses have no box of their own. They go with the element they are in.
    return here || children.some(child => child.box !== undefined || child.children.length > 0) ? { ...line, children } : undefined
  }
  const out: string[] = []
  const write = (line: Line, depth: number) => { out.push(`${'  '.repeat(depth)}- ${line.text}`); for (const child of line.children) write(child, depth + 1) }
  for (const line of top) { const kept = visible(line, line.box === undefined && line.children.length === 0); if (kept) write(kept, 0) }
  return out.join('\n')
}
