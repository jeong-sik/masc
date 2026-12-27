// node run/journeys.mjs OUT: goes through the designs that pages.mjs has drawn, as somebody with a phone or a mouse does, and takes
// a picture after each step.
import { mkdir, readdir, readFile, writeFile } from 'node:fs/promises'
import { join } from 'node:path'
import { drawAll } from '../src/eyes/rest.ts'
import { readFrame } from '../src/frames.ts'
import { browser, open } from './press.mjs'

const out = process.argv[2], from = await browser(), short = JSON.stringify
const pagesOf = async design => new Map(await Promise.all((await readdir(join(out, 'pages', design))).filter(f => f.endsWith('.html')).map(async f => [f.slice(0, -5), (await readFile(join(out, 'pages', design, f), 'utf8')).replace(/<meta http-equiv="Content-Security-Policy"[^>]*>\n?/, '')])))
const JOURNEYS = [
  ['sign-up', 'email', '390', [['press', '.next'], ['fill', 'input[name=email]', 'mina@'], ['press', '.next'], ['fill', 'input[name=email]', 'mina@example.com'], ['press', '.next'], ['press', '.next'], ['fill', 'input[name=code]', '123456'], ['press', '.next'],
    ['fill', 'input[name=name]', '김미나'], ['press', '.next'], ['press', '.next'], ['press', '.pick label:nth-of-type(2)'], ['press', '.next']]],
  ['slow-bread', 'home', '390', [['press', '.button'], ['press', '.button'], ['press', 'main p a'], ['press', 'nav a:nth-child(2)'], ['press', '.button']]],
  ['slow-bread', 'home', '1440', [['press', 'nav a:nth-child(2)'], ['press', '.button'], ['press', 'fieldset label:nth-of-type(3)'], ['press', 'main p a']]],
  ['order-desk', 'orders', '1440', [['press', '.list a'], ['press', 'button[command=show-modal]'], ['press', '.list a'], ['press', 'dialog button'], ['press', 'header a']]],
  ['order-desk', 'order', '390', [['press', 'button[command=show-modal]'], ['press', 'dialog button:nth-of-type(2)']]],
]
for (const [design, start, size, steps] of JOURNEYS) {
  const to = join(out, 'journeys', `${design}-${start}-${size}`)
  await mkdir(to, { recursive: true })
  console.log(`\n== ${design} from ${start} at ${size}`)
  const now = await open(from, await pagesOf(design), start, readFrame(size)), began = performance.now()
  const keep = async (i, said) => {
    await now.leave(); await now.page.run(drawAll, false); await now.page.run(async () => { await document.fonts.ready }); await now.settle()
    const stands = await now.state()
    await writeFile(join(to, `${String(i).padStart(2, '0')}.png`), await now.shot(true))
    console.log(`  ${i} ${said}: ${stands.at || '–'} ${short({ here: stands.here, focus: stands.focus, wrong: stands.wrong, open: stands.open, says: stands.says })}, ${Math.round(performance.now() - began)} ms since it began`)
  }
  await keep(0, 'opens')
  for (const [i, [what, selector, text]] of steps.entries()) {
    if (what === 'fill') { await now.fill(selector, text); await keep(i + 1, `${selector} is given ${text}`); continue }
    const { spot, pressed, asked } = await now.press(selector, { wait: 250 })
    await keep(i + 1, pressed ? `${selector} pressed, asked ${short(asked)}` : `${selector} cannot be pressed: ${short(spot)}`)
  }
  await now.close()
}
await from.close()
