// node run/far.mjs OUT CHROME PACKAGES: opens what the engine drew in the Chrome that showed the originals and without a
// network, and tells how far each is from its original. A text is held by how wide its letters are
// together, which other lines do not change. Where its original is set in another font or weight, its size says nothing, and it is
// only counted: a page can ask Google for other weights than it wears, or name a font that nothing brings to it.
// It ends with 1 when the engine has lost a text, or draws one in the font of its original and in another size. On a page
// whose texts all have the fonts of the original it ends so too when a line breaks elsewhere, a text has moved or the height is
// another, and when no text at all of a page could be held.
import { mkdir, readdir, readFile, writeFile } from 'node:fs/promises'
import { join, resolve } from 'node:path'
import { pathToFileURL } from 'node:url'
import { readPng } from '../src/eyes/png.ts'
import { open, picture, rested } from './take.mjs'
import { WIDTHS } from './widths.mjs'
import { words } from './words.mjs'

/** Steps of 255 that nobody sees. The run of `lift` allows as much. */
const UNSEEN = 3
/** A browser reckons in 64ths of a px, and each word of a text can be rounded once. So much is no other size. */
const ROUNDED = 0.0005, LEAST = 0.1
const MOVED = 1
const WAY = 'after'
const [, , out, program, packages] = process.argv, { chromium } = await import(pathToFileURL(join(packages, 'playwright-core', 'index.mjs')).href)

/** Each text of the original with the same text of the drawing. */
function pairs(original, drawn) {
  let next = 0
  return original.flatMap(one => {
    const at = drawn.findIndex((other, i) => i >= next && other.text === one.text)
    if (at < 0) return []
    next = at + 1
    return [[one, drawn[at]]]
  })
}
/** The points that differ, and all that only one of the two pictures has. */
function apart(a, b) {
  const width = Math.min(a.width, b.width), height = Math.min(a.height, b.height)
  let points = Math.max(a.width, b.width) * Math.max(a.height, b.height) - width * height
  const one = a.data, other = b.data, isFar = (i, k) => Math.abs(one[i] - other[k]) > UNSEEN
  for (let y = 0; y < height; y++) for (let x = 0; x < width; x++) {
    const i = (y * a.width + x) * a.channels, k = (y * b.width + x) * b.channels
    if (isFar(i, k) || isFar(i + 1, k + 1) || isFar(i + 2, k + 2)) points++
  }
  return points
}
const middle = all => all.toSorted((a, b) => a - b)[Math.floor(all.length / 2)] ?? 1
const percent = share => `${(100 * share).toFixed(1)}%`

const browser = await open(chromium, program), found = []
let failed = 0
const seen = async (file, [width, height]) => {
  const context = await browser.newContext({ viewport: { width, height }, reducedMotion: 'reduce', timezoneId: 'Asia/Seoul' })
  try {
    await context.setOffline(true)
    const page = await context.newPage()
    await page.goto(pathToFileURL(resolve(file)).href)
    await rested(page)
    await picture(page)
    await rested(page)
    return { png: await picture(page), words: await words(page) }
  } finally { await context.close() }
}
const address = png => `data:image/png;base64,${png.toString('base64')}`
/** What is seen of a page, for people: both beside each other, and its largest words in their real size under each other. */
async function shown(name, both, biggest) {
  const context = await browser.newContext({ viewport: { width: 1500, height: 900 } }), page = await context.newPage()
  try {
    const said = ['original', 'drawn']
    await page.setContent(`<style>body{margin:0;font:14px sans-serif;display:flex;gap:6px;background:#888}div{flex:1}img{width:100%;display:block}</style>${both.map((png, i) => `<div>${said[i]}<img src="${address(png)}"></div>`).join('')}`)
    await writeFile(join(out, 'side', `${name}.jpg`), await page.screenshot({ fullPage: true, type: 'jpeg', quality: 80 }))
    await page.setViewportSize({ width: 900, height: 300 })
    await page.setContent(`<style>body{margin:0;font:14px sans-serif;background:#888}div{width:900px;height:240px;overflow:hidden;position:relative;margin-bottom:4px}img{position:absolute}</style>${both.map((png, i) => `${said[i]}<div><img src="${address(png)}" style="left:${20 - Math.round(biggest[i].x)}px;top:${20 - Math.round(biggest[i].y)}px"></div>`).join('')}`)
    await writeFile(join(out, 'close', `${name}.png`), await page.screenshot({ fullPage: true }))
  } finally { await context.close() }
}

await mkdir(join(out, 'side'), { recursive: true }); await mkdir(join(out, 'close'), { recursive: true })
for (const file of (await readdir(join(out, 'original'))).filter(name => name.endsWith('.words.json')).sort()) {
  const name = file.slice(0, -'.words.json'.length), size = WIDTHS.find(([width]) => name.endsWith(`-${width}`)), stem = name.slice(0, name.lastIndexOf('-'))
  try {
    const original = { png: await readFile(join(out, 'original', `${name}.png`)), words: JSON.parse(await readFile(join(out, 'original', file), 'utf8')) }, drawn = await seen(join(out, WAY, `${stem}.page.html`), size)
    const was = readPng(original.png), is = readPng(drawn.png), both = pairs(original.words, drawn.words), others = both.filter(([a, b]) => a.font !== b.font), held = both.filter(([a, b]) => a.font === b.font)
    const whole = held.filter(([a, b]) => a.lines === b.lines), shares = whole.map(([a, b]) => b.width / a.width), sized = whole.filter(([a, b]) => Math.abs(b.width - a.width) > LEAST + ROUNDED * a.width)
    const row = {
      name, texts: original.words.length, wanting: original.words.length - both.length, higher: is.height - was.height, held: held.length, others: others.length, share: middle(shares), most: shares.reduce((far, one) => (Math.abs(one - 1) > Math.abs(far - 1) ? one : far), 1),
      sized: sized.length, broken: both.filter(([a, b]) => a.lines !== b.lines).length, moved: both.filter(([a, b]) => Math.abs(a.x - b.x) > MOVED || Math.abs(a.y - b.y) > MOVED).length,
      points: apart(was, is) / (Math.max(was.width, is.width) * Math.max(was.height, is.height)),
    }
    const isOff = row.wanting > 0 || row.sized > 0 || row.held === 0 || (row.others === 0 && (row.broken > 0 || row.moved > 0 || row.higher !== 0))
    if (isOff) failed++
    found.push(row)
    console.log(`${isOff ? 'FAILED ' : ''}${name}: ${was.width}x${was.height}, ${row.texts} texts: ${row.higher ? `${Math.abs(row.higher)}px ${row.higher > 0 ? 'higher' : 'lower'}` : 'as high'}; ${row.sized} of ${row.held} texts in another size, ${percent(row.share)} in the middle and ${percent(row.most)} at most; ${row.others} in another font; ${row.broken} in other lines; ${row.moved} moved; ${percent(row.points)} of the points${row.wanting ? `; ${row.wanting} texts are not there` : ''}`)
    for (const [a, b] of sized.slice(0, 4)) console.log(`    "${a.text.slice(0, 24)}" in ${a.font}: ${a.width.toFixed(1)} is ${b.width.toFixed(1)}`)
    for (const [fonts, all] of Map.groupBy(others, ([a, b]) => `${a.font} is ${b.font}`)) console.log(`    ${all.length} in another font: ${fonts}, as in "${all[0][0].text.slice(0, 24)}"`)
    const largest = original.words.reduce((a, b) => (parseFloat(b.size) > parseFloat(a.size) ? b : a)), at = original.words.indexOf(largest)
    await shown(name, [original.png, drawn.png], [largest, drawn.words[at]?.text === largest.text ? drawn.words[at] : largest])
  } catch (problem) { failed++; console.log(`FAILED ${name}: ${problem instanceof Error ? problem.stack : problem}`) }
}
await browser.close()
await writeFile(join(out, 'far.json'), JSON.stringify(found, null, 1))
const sum = of => found.reduce((all, row) => all + of(row), 0)
console.log(`== together\n${found.length} pages, ${sum(row => row.texts)} texts: ${found.filter(row => row.higher === 0).length} as high as the original; ${sum(row => row.sized)} of ${sum(row => row.held)} texts in another size; ${sum(row => row.others)} in another font; ${sum(row => row.broken)} in other lines; ${sum(row => row.moved)} moved; ${percent(sum(row => row.points) / found.length)} of the points on average; ${found.filter(row => row.points === 0).length} the same to the last point`)
process.exitCode = failed || !found.length ? 1 : 0
