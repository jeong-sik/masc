import { mkdir, readFile, writeFile } from 'node:fs/promises'
import { join } from 'node:path'
import { test } from 'node:test'
import type { Given, MeasuredElement, SheetEdit } from '../src/protocol.ts'
import { start } from '../test/program.ts'

const out = process.env.OUT!
const FRAMES = ['390', '1440']

test('a page before and after', { timeout: 280_000 }, async t => {
  await mkdir(out, { recursive: true })
  const { told, hello, kept, drawn } = await start(t)
  await hello()
  for (const name of ['tasteful-bakery', 'plain-energy', 'tasteful-pricing']) {
    const sheet = await kept.put(await readFile(join('scripts/planted', `${name}.html`), 'utf8'))
    const page = { lang: 'ko', order: [], sheet, parts: [], pictures: [] }
    const draw = async (draft: typeof page) => {
      const from = performance.now(), made = await told({ ask: 'draw', draft, frames: FRAMES, brief: '' })
      return { ...made, took: performance.now() - from }
    }
    const before = await draw(page), lines: string[] = [`# ${name}`, `drawn in ${before.took.toFixed(0)} ms`]
    const { facts } = before.frames[0]!, from = performance.now()
    const { elements } = await told({ ask: 'measured', facts })
    lines.push(`measured in ${(performance.now() - from).toFixed(0)} ms, ${elements.length} elements`)
    const pick = (what: string, is: (e: MeasuredElement) => boolean) => elements.find(is) ?? (lines.push(`nothing is ${what}`), undefined)
    const button = pick('a button', e => (e.tag === 'a' || e.tag === 'button') && !!e.fill && !!e.room?.width)
    const title = pick('a title', e => /^h[12]$/.test(e.tag) && !!e.font && !!e.room?.width)
    const words = pick('a line of words', e => e.tag === 'p' && !!e.font && !!e.room?.width)
    const row = pick('a row', e => e.room?.sets?.as === 'row' && e.room.sets.gap > 0)
    const wishes: readonly (readonly [MeasuredElement | undefined, Given])[] = [
      [button, { width: 'fill', radius: 12, ground: '#0b5f8a', ink: '#ffffff', align: 'center' }],
      [title, { size: 30, lead: 1.27, align: 'center' }],
      [words, { moved: { x: 24, y: -10 }, opacity: 0.6 }],
      [row, { gap: 4 }],
    ]
    const edits = wishes.flatMap(([on, give]): SheetEdit[] => on ? [{ give, of: on.mark, facts }] : [])
    lines.push(...wishes.map(([on, give]) => `${on ? `${on.mark} ${on.tag} ${on.label.slice(0, 20)} ${JSON.stringify(on.room)}` : 'none'} <- ${JSON.stringify(give)}`))
    const since = performance.now(), tried = await told({ ask: 'try', draft: page, frame: '390', facts, edits })
    lines.push(`tried in ${(performance.now() - since).toFixed(0)} ms, ${tried.width} x ${tried.height}`)
    const again = performance.now()
    await told({ ask: 'try', draft: page, frame: '390', facts, edits: edits.map(e => 'give' in e ? { ...e, give: { ...e.give, opacity: 0.9 } } : e) })
    lines.push(`tried once more in ${(performance.now() - again).toFixed(0)} ms`)
    const made = await told({ ask: 'edit', sheet, parts: [], edits })
    lines.push(...(made.sheet.match(/<style data-by-hand>[^]*?<\/style>/) ?? ['no sheet of a hand']))
    const after = await draw({ ...page, sheet: await kept.put(made.sheet) })
    lines.push(`drawn again in ${after.took.toFixed(0)} ms`)
    const had = new Set(before.notes), has = new Set(after.notes)
    lines.push('## what the engine no longer says', ...before.notes.filter(note => !has.has(note)), '## what it says now', ...after.notes.filter(note => !had.has(note)))
    const readings = (made: typeof before) => made.bounds.flatMap(b => b.readings.map(r => `${b.text}: ${r.say}`.slice(0, 260)))
    const was = new Set(readings(before))
    lines.push('## readings that are new', ...readings(after).filter(line => !was.has(line)))
    const save = async (sha: string, as: string) => writeFile(join(out, `${name}.${as}.png`), (await drawn.get(sha))!)
    await save(before.frames[0]!.picture, '390.before'); await save(tried.picture, '390.tried'); await save(after.frames[0]!.picture, '390.after')
    await save(before.frames[1]!.picture, '1440.before'); await save(after.frames[1]!.picture, '1440.after')
    await writeFile(join(out, `${name}.txt`), lines.join('\n') + '\n')
  }
})
