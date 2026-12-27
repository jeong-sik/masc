// The real worker and its real engine, called with what models wrote. For each
// design whole/calls holds a list of calls, in the order in which its Keeper
// made them. What the Keeper is told lies in --out, one file for each call, and
// in pages/ every draft as it leaves with a release, to be measured beside pages
// that were drawn without the studio.
//
//   node whole/desk.ts --worker FILE --package FOLDER --out FOLDER
import { mkdirSync, readdirSync, readFileSync, writeFileSync } from 'node:fs'
import { basename, join, resolve } from 'node:path'
import { parseArgs } from 'node:util'
import { begin, call, drawn, end, goesOut, newest, part, patiently, summed } from './play.ts'

const { values: { out = '' } } = parseArgs({ options: { out: { type: 'string' } }, strict: false }) as { values: { out?: string } }
const pages = join(resolve(out), 'pages'), folder = join(import.meta.dirname, 'calls')
/** What an answer says of a drawing that takes longer than it waits. */
const LATE = /Its drawing is still being made/
interface Call { readonly tool: string; readonly arguments: object }

mkdirSync(pages, { recursive: true })
await begin()
for (const file of readdirSync(folder).filter(name => name.endsWith('.json')).sort()) {
  const design = basename(file, '.json'), calls = JSON.parse(readFileSync(join(folder, file), 'utf8')) as readonly Call[]
  await part(design, async () => {
    for (const [i, { tool, arguments: args }] of calls.entries()) {
      const { text } = await patiently(`${design}-${i + 1}`, design, tool, args)
      if (!LATE.test(text)) continue
      // Then a Keeper does what the answer says: it looks, and reads what came of it.
      const n = await newest(design)
      await drawn(`${design}-${i + 1}`, design, design, n)
      await call(`${design}-${i + 1}-report`, design, 'design_read', { of: `${design}/${n}`, what: 'report' })
    }
    for (let n = 1, last = await newest(design); n <= last; n++) {
      await drawn(`${design}-${n}`, design, design, n)
      // One that could not be drawn does not leave, and is no reason to keep back those after it.
      const out = await goesOut(`${design}-out-${n}`, design, { draft: `${design}/${n}` }).catch((problem: Error) => { process.stdout.write(`${problem.message}\n`) })
      if (out) writeFileSync(join(pages, `${design}-${n}.html`), out.files.get('page.html') ?? '')
    }
  })
}
await end()
// A call that is refused is no fault of the studio, and is told to the Keeper. So this fails only where the worker itself does.
summed()
