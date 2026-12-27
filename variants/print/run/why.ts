// Which emoji Chromium cannot print on a Mac, at which size, and what broke.   node run/why.ts OUT
import { execFile } from 'node:child_process'
import { existsSync } from 'node:fs'
import { readdir, readFile, writeFile } from 'node:fs/promises'
import { homedir } from 'node:os'
import { join } from 'node:path'
import { setTimeout as pause } from 'node:timers/promises'
import { promisify } from 'node:util'
import { readPdf } from '../src/carry/pdf.ts'
import { picturesOn } from '../src/carry/pictured.ts'
import { type Browser, startBrowser } from '../src/eyes/browser.ts'
import { draw } from '../src/eyes/look.ts'
import { findBrowser } from '../src/find-browser.ts'

const run = promisify(execFile), program = (await findBrowser(undefined))!, reports = join(homedir(), 'Library/Logs/DiagnosticReports')
const reported = async () => new Set(existsSync(reports) ? (await readdir(reports)).filter(n => n.endsWith('.ips')) : []), before = await reported()
let browser: Browser = await startBrowser(program)
const page = (body: string, css = '') => `<!doctype html><html lang="ko"><head><meta charset="utf-8"><title>Why</title><style>body{margin:0;padding:40px;font-family:sans-serif}p{margin:0;white-space:nowrap}${css}</style></head><body>${body}</body></html>`
async function printed(html: string, options: Record<string, unknown> = {}): Promise<string> {
  try {
    const sheet = await draw(browser, html)
    try {
      await sheet.wants({ width: 1080, height: 1350, fixed: true, dark: false })
      const { data } = await sheet.call('Page.printToPDF', { printBackground: true, preferCSSPageSize: true, paperWidth: 11.25, paperHeight: 14.0625, marginTop: 0, marginBottom: 0, marginLeft: 0, marginRight: 0, pageRanges: '1', ...options })
      const file = Buffer.from(String(data), 'base64'), pictures = picturesOn(readPdf(file)).filter(p => p.as === 'letter')
      return `yes, ${(file.length / 1000).toFixed(0)} kB, ${pictures.length} fonts of pictures, ${pictures.map(p => p.across).join('/')} px`
    } finally { await sheet.close().catch(() => undefined) }
  } catch (problem) {
    const why = String(problem).split('\n')[0]
    // One that is gone answers nothing more.
    if (/closed|gone|ended/i.test(why ?? '')) browser = await startBrowser(program)
    return `NO: ${why}`
  }
}
const ALL = ['🦊', '🥐', '⏰', '❤️', '1️⃣', '🇰🇷', '👍🏽', '👩🏽‍🚀', '🧑🏻‍🤝‍🧑🏿', '👨‍👩‍👧‍👦', '🏴󠁧󠁢󠁥󠁮󠁧󠁿', '🫠'], SIZES = [9, 11, 13, 14, 16, 18, 20, 22, 24, 28, 34, 44, 60, 100, 160, 200, 255, 257, 260, 300, 400, 700]
console.log(browser.product)
for (const emoji of ALL) console.log(`${emoji} at 44px: ${await printed(page(`<p style="font-size:44px">${emoji}</p>`))}`)
for (const size of SIZES) console.log(`🦊 at ${size}px: ${await printed(page(`<p style="font-size:${size}px">🦊</p>`))}`)
for (const size of [11, 22, 60, 260]) console.log(`all at ${size}px: ${await printed(page(`<p style="font-size:${size}px;white-space:normal">${ALL.join(' ')}</p>`))}`)
for (const more of ['transform:rotate(-4deg)', 'opacity:.6', 'transform:rotate(-4deg);opacity:.6', 'font-weight:700', 'font-style:italic', 'text-shadow:0 2px 6px #0008', 'filter:blur(0)', 'letter-spacing:.1em', 'color:#0000', '-webkit-text-stroke:2px #c33']) console.log(`🦊 with ${more}: ${await printed(page(`<p style="font-size:60px;${more}">🦊</p>`))}`)
const sheet = await readFile(join(import.meta.dirname, 'designs/h14-emoji/page.html'), 'utf8'), lines = [...sheet.matchAll(/<p style[^]*?<\/p>|<b>[^]*?<\/b>/g)].map(m => m[0])
console.log(`the whole sheet: ${await printed(sheet)}`)
console.log(`the whole sheet with tags: ${await printed(sheet, { generateTaggedPDF: true })}, and without: ${await printed(sheet, { generateTaggedPDF: false })}`)
for (const [i, line] of lines.entries()) console.log(`line ${i} (${/font-size:\d+px[^"]*/.exec(line)?.[0] ?? '260px'}) alone: ${await printed(sheet.replace(/<body>[^]*<\/body>/, `<body>${line}</body>`))}; the sheet without it: ${await printed(sheet.replace(line, ''))}`)
for (const emoji of ALL) console.log(`the sheet without ${emoji}: ${await printed(sheet.replaceAll(emoji, ''))}`)
for (const size of [2, 4, 6, 8, 10, 12]) console.log(`the first ${size} lines: ${await printed(sheet.replace(/<body>[^]*<\/body>/, `<body>${lines.slice(0, size).join('')}</body>`))}`)
await browser.close().catch(() => undefined)

// What it says itself, and what the system says of what broke.
await writeFile('/tmp/whole.html', sheet)
const said = await run(program, ['--headless', '--no-sandbox', '--enable-logging=stderr', '--v=1', '--print-to-pdf=/tmp/whole.pdf', '--no-pdf-header-footer', 'file:///tmp/whole.html'], { timeout: 60_000, maxBuffer: 1e8 }).then(r => r.stderr, (e: { stderr?: string }) => e.stderr ?? String(e))
console.log('== in its own words'); console.log(said.split('\n').filter(line => /print|pdf|crash|composit|fail|error|utility|font/i.test(line)).slice(-40).map(line => line.slice(0, 260)).join('\n'))
await pause(8000)
const broken = [...await reported()].filter(name => !before.has(name))
console.log(`== ${broken.length} reports`)
for (const name of broken.slice(0, 3)) {
  const text = await readFile(join(reports, name), 'utf8'), body = JSON.parse(text.slice(text.indexOf('\n') + 1)) as { procName: string; exception: unknown; asi?: unknown; usedImages: { name?: string }[]; threads: { triggered?: boolean; frames: { imageIndex: number; symbol?: string; imageOffset: number }[] }[] }
  console.log(name, body.procName, JSON.stringify(body.exception), JSON.stringify(body.asi ?? ''))
  for (const frame of body.threads.find(t => t.triggered)?.frames.slice(0, 30) ?? []) console.log('  ', body.usedImages[frame.imageIndex]?.name, frame.symbol ?? '', frame.imageOffset)
}
