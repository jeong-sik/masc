import { mkdir, mkdtemp, readFile, realpath } from 'node:fs/promises'
import { join } from 'node:path'

// A recording is local to one context. Share only the browser process.
export async function runToolSeriesBatch(chromium, paths, output, exercise) {
  const cases = []
  const seen = new Set()
  for (const path of paths) {
    const file = await realpath(path)
    if (seen.has(file)) continue
    seen.add(file)
    const recording = JSON.parse(await readFile(file, 'utf8'))
    if (!recording?.buckets?.length || !recording.total) {
      throw new Error('A recording needs tool series buckets and a total')
    }
    cases.push(recording)
  }
  if (!paths.length) cases.push(null)
  await mkdir(output, { recursive: true })
  const group = cases.length > 1 ? await mkdtemp(join(output, 'tool-series-')) : null
  const failures = []
  const browser = await chromium.launch({ headless: true })
  try {
    for (const [index, recording] of cases.entries()) {
      const folder = group ? join(group, String(index + 1)) : output
      if (group) {
        await mkdir(folder)
        console.log(`Recording ${index + 1} screenshots in ${folder}`)
      }
      const context = await browser.newContext({
        viewport: { width: 1360, height: 2000 }, timezoneId: 'Asia/Seoul',
      })
      try {
        await exercise(context, recording, folder)
      } catch (error) {
        failures.push(new Error(`Tool series case ${index + 1} failed`, { cause: error }))
      } finally {
        await context.close()
      }
    }
  } finally {
    await browser.close()
  }
  if (failures.length) throw new AggregateError(failures, 'Tool series checks failed')
}
