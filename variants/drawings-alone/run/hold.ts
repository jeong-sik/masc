// How much of each drawing looks another way alone than on its page.
import { existsSync } from 'node:fs'
import { readFile } from 'node:fs/promises'
import { readPng } from '../src/eyes/png.ts'
const out = process.argv[2]!, places = JSON.parse(await readFile(`${out}/places.json`, 'utf8')) as Record<string, readonly (readonly [number, number, number, number] | null)[]>
for (const [name, all] of Object.entries(places)) {
  if (!existsSync(`${out}/${name}.alone.png`)) continue
  const [a, b] = await Promise.all(['page', 'alone'].map(async which => readPng(await readFile(`${out}/${name}.${which}.png`)))) as [ReturnType<typeof readPng>, ReturnType<typeof readPng>], bad: string[] = []
  let worst = 0
  for (const [i, place] of all.entries()) {
    if (!place) continue
    const [x, y, w, h] = place.map(n => Math.round(n * 2)) as [number, number, number, number]
    let far = 0, count = 0
    for (let py = Math.max(0, y); py < Math.min(a.height, y + h); py++) for (let px = Math.max(0, x); px < Math.min(a.width, x + w); px++) {
      count++
      const k = (py * a.width + px)
      if ([0, 1, 2].some(c => Math.abs(a.data[k * a.channels + c]! - b.data[k * b.channels + c]!) > 40)) far++
    }
    const share = count ? (100 * far) / count : 0
    worst = Math.max(worst, share)
    if (share > 0.5) bad.push(`   drawing ${i + 1} at ${place.map(n => n.toFixed(0)).join(' ')}: ${share.toFixed(1)}% of it`)
  }
  console.log(name.padEnd(28), `${all.length} drawings`.padEnd(14), `worst ${worst.toFixed(2)}%`)
  for (const line of bad.slice(0, 8)) console.log(line)
}
