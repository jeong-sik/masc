// The fonts a sheet carries. A drawing cannot reach the network, so the letters
// it needs are fetched here first, only those letters, and put inside it.
import { createHash } from 'node:crypto'
import { mkdir, readFile, rename, writeFile } from 'node:fs/promises'
import { join } from 'node:path'
import table from '../data/fonts.json' with { type: 'json' }
import type { Cut } from './compose.ts'
import type { Letters } from './eyes/page.ts'

type Axis = 'opsz' | 'wdth' | 'wght'
export interface Family {
  readonly family: string
  readonly category: string
  readonly korean: boolean
  readonly italic: boolean
  readonly weights: readonly number[]
  readonly axes: Partial<Record<Axis, readonly [number, number]>>
}

export const families: ReadonlyMap<string, Family> = new Map((table as unknown as [string, string, number, number, number[], Family['axes']][])
  .map(([family, category, korean, italic, weights, axes]) => [family.toLowerCase(), { family, category, korean: !!korean, italic: !!italic, weights, axes }]))

/** One file of the store: these letters of this cut. */
interface Kept { readonly file: string; readonly chars: string }
type Index = Record<string, Kept[]>

export interface FontStore {
  /** What is kept of the families this text names. */
  known(text: string): Promise<Cut[]>
  /** Brings in the letters that are not kept yet. True when anything came. */
  bring(letters: readonly Letters[]): Promise<Brought>
}
export interface Brought { readonly added: number; readonly failed: readonly { readonly family: string; readonly why: string }[] }

// Longer addresses are answered with a font that lacks the last letters.
const AT_ONCE = 500
const PATIENCE = 20_000
// The service sends woff2 to browsers that read it.
const READS_WOFF2 = 'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/140.0.0.0 Safari/537.36'

interface Wanted { readonly family: Family; readonly weight: string; readonly italic: boolean; readonly wide: boolean }
const keyOf = ({ family, weight, italic, wide }: Wanted) => [family.family, weight, italic ? 'italic' : 'normal', wide ? 'wide' : ''].join('|')

const nearest = (list: readonly number[], weight: number) => list.toSorted((a, b) => Math.abs(a - weight) - Math.abs(b - weight))[0]!

export function wantedFor(l: Pick<Letters, 'family' | 'weight' | 'italic' | 'stretch'>): Wanted | undefined {
  const family = families.get(l.family.toLowerCase())
  if (!family) return undefined
  const { wght } = family.axes
  return { family, weight: wght ? `${wght[0]} ${wght[1]}` : String(nearest(family.weights, l.weight)), italic: l.italic && family.italic, wide: l.stretch !== 100 && !!family.axes.wdth }
}

function address({ family, weight, italic, wide }: Wanted, chars: string): string {
  const axes: [string, string][] = []
  if (italic) axes.push(['ital', '1'])
  if (family.axes.opsz) axes.push(['opsz', family.axes.opsz.join('..')])
  if (wide && family.axes.wdth) axes.push(['wdth', family.axes.wdth.join('..')])
  axes.push(['wght', weight.replace(' ', '..')])
  const spec = `${axes.map(a => a[0]).join(',')}@${axes.map(a => a[1]).join(',')}`
  return `https://fonts.googleapis.com/css2?family=${encodeURIComponent(family.family).replaceAll('%20', '+')}:${spec}&display=block&text=${encodeURIComponent(chars)}`
}

const rangeOf = (chars: string) => [...chars].map(c => `U+${c.codePointAt(0)!.toString(16)}`).join(', ')
const chunks = (chars: string[], size: number) => Array.from({ length: Math.ceil(chars.length / size) }, (_, i) => chars.slice(i * size, (i + 1) * size).join(''))

async function get(url: string): Promise<Response> {
  const ask = () => fetch(url, { headers: { 'user-agent': READS_WOFF2 }, signal: AbortSignal.timeout(PATIENCE) })
  // A lost connection is tried once more: a picture in another font is worth little.
  const answer = await ask().catch(ask)
  if (!answer.ok) throw new Error(`${new URL(url).host} answered ${answer.status}`)
  return answer
}

/** What went wrong. A failed fetch keeps it in its cause. */
function reason(problem: unknown): string {
  if (!(problem instanceof Error)) return String(problem)
  return problem.cause instanceof Error ? `${problem.message}, ${problem.cause.message}` : problem.message
}

export function openFonts(folder: string): FontStore {
  const listed = join(folder, 'fonts.json')
  let index: Promise<Index> | undefined
  const read = (): Promise<Index> => (index ??= readFile(listed, 'utf8').then(t => JSON.parse(t) as Index, (problem: NodeJS.ErrnoException) => { if (problem.code === 'ENOENT') return {} as Index; throw problem }))
  const write = async (name: string, data: Buffer | string) => {
    const stage = join(folder, `.${name}.${process.pid}`)
    await writeFile(stage, data)
    await rename(stage, join(folder, name))
  }
  const cut = async (key: string, { file, chars }: Kept): Promise<Cut> => {
    const [family = '', weight = '', slant] = key.split('|')
    return { family, weight, italic: slant === 'italic', range: rangeOf(chars), data: await readFile(join(folder, file)) }
  }
  return {
    async known(text) {
      const kept = await read(), low = text.toLowerCase()
      const named = Object.entries(kept).filter(([key]) => low.includes(key.split('|')[0]!.toLowerCase()))
      return Promise.all(named.flatMap(([key, files]) => files.map(f => cut(key, f))))
    },
    async bring(letters) {
      const kept = await read(), failed: { family: string; why: string }[] = []
      const missing = new Map<string, { wanted: Wanted; chars: Set<string> }>()
      for (const l of letters) {
        const wanted = wantedFor(l)
        if (!wanted) continue
        const key = keyOf(wanted), have = new Set((kept[key] ?? []).flatMap(k => [...k.chars]))
        for (const c of l.chars) if (!have.has(c)) {
          const one = missing.get(key) ?? { wanted, chars: new Set<string>() }
          one.chars.add(c); missing.set(key, one)
        }
      }
      let added = 0
      await mkdir(folder, { recursive: true })
      for (const [key, { wanted, chars }] of missing) {
        try {
          for (const part of chunks([...chars].sort(), AT_ONCE)) {
            const css = await (await get(address(wanted, part))).text(), url = /url\((https:\/\/fonts\.gstatic\.com\/[^)]+)\)/.exec(css)?.[1]
            if (!url) throw new Error('the font service sent no font')
            const data = Buffer.from(await (await get(url)).arrayBuffer()), file = `${createHash('sha256').update(data).digest('hex')}.woff2`
            await write(file, data)
            ;(kept[key] ??= []).push({ file, chars: part })
            added++
          }
        } catch (problem) { failed.push({ family: wanted.family.family, why: reason(problem) }) }
      }
      if (added) await write('fonts.json', JSON.stringify(kept))
      return { added, failed }
    },
  }
}
