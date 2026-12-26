// What a question costs: the memory of the whole browser, and how long it takes until another draft is on the screen.
// Once for a question as people get it, once for the largest that can be asked. Each browser runs alone. The machine has
// no graphics card of its own, so the times are longer than on a telephone; what counts here is the memory.
import { execFileSync } from 'node:child_process'
import { createHash } from 'node:crypto'

/** Five drafts of 16,000 rows at both widths, the narrow one twice as fine: more the engine does not draw. */
async function drawTallest(browser) {
  const page = await browser.newPage()
  const drawn = await page.evaluate(async () => {
    const made = []
    for (let draft = 1; draft <= 5; draft++) {
      for (const [frame, width, height, fine] of [['390', 390, 8000, 2], ['1440', 1440, 16000, 1]]) {
        const canvas = document.createElement('canvas')
        canvas.width = width * fine
        canvas.height = height * fine
        const pen = canvas.getContext('2d')
        pen.scale(fine, fine)
        pen.fillStyle = `hsl(${draft * 60} 40% 96%)`
        pen.fillRect(0, 0, width, height)
        for (let top = 0; top < height; top += 1000) {
          const sky = pen.createLinearGradient(0, top, width, top + 300)
          sky.addColorStop(0, `hsl(${draft * 60 + top / 50} 70% 45%)`)
          sky.addColorStop(1, `hsl(${draft * 60 + top / 50 + 90} 60% 80%)`)
          pen.fillStyle = sky
          pen.fillRect(0, top, width, 300)
          pen.fillStyle = '#222'
          pen.font = '18px sans-serif'
          for (let line = top + 340; line < top + 980; line += 28) pen.fillText(`${draft} ${line} the bread is on the table at seven `.repeat(8), 24, line)
        }
        const blob = await new Promise(done => canvas.toBlob(done, 'image/webp', 0.86))
        const url = await new Promise(done => {
          const reader = new FileReader()
          reader.onload = () => done(reader.result)
          reader.readAsDataURL(blob)
        })
        made.push([`tall-${draft}.${frame}`, { type: blob.type, width, height, base64: url.slice(url.indexOf(',') + 1) }])
      }
    }
    return made
  })
  await page.close()
  return JSON.stringify(Object.fromEntries(drawn.map(([name, one]) =>
    [name, { ...one, sha: createHash('sha256').update(Buffer.from(one.base64, 'base64')).digest('hex') }])))
}

const UNITS = { B: 1, KB: 1024, MB: 1024 ** 2, GB: 1024 ** 3 }
/** What the processes of the browser hold, in megabytes, as the system counts it. No other browser runs meanwhile. */
function held() {
  const pids = execFileSync('ps', ['-axwwo', 'pid=,command='], { encoding: 'utf8' }).split('\n')
    .filter(line => line.includes('ms-playwright/')).map(line => line.trim().split(/\s+/)[0])
  const told = execFileSync('sudo', ['-n', 'footprint', ...pids.flatMap(pid => ['-p', pid])], { encoding: 'utf8', maxBuffer: 64 * 1024 ** 2 })
  const sizes = [...told.matchAll(/^\s+phys_footprint: ([\d.]+) (B|KB|MB|GB)$/gm)].map(([, size, unit]) => Number(size) * UNITS[unit])
  if (sizes.length !== pids.length) throw new Error(`the system told of ${sizes.length} of ${pids.length} processes`)
  return Math.round(sizes.reduce((sum, size) => sum + size, 0) / UNITS.MB)
}

/** Waits until the board asks for no more pictures. */
async function allFetched(page) {
  await page.waitForSelector('.db-stage')
  for (let before = -1; ;) {
    const now = await page.evaluate(() => globalThis.studio.calls.length)
    if (now === before) return
    before = now
    await page.waitForTimeout(1500)
  }
}

/** The longest wait from a finger or a key to the screen that answers it, in milliseconds. */
async function waited(page, act) {
  await page.evaluate(() => { globalThis.waits = [] })
  await act()
  await page.waitForTimeout(1200)
  return page.evaluate(() => (PerformanceObserver.supportedEntryTypes.includes('event')
    ? Math.max(0, ...globalThis.waits) || 'less than 16' : 'not told by this browser'))
}

export async function cost({ chromium, webkit, open, go, press, log }) {
  const first = await chromium.launch()
  const tallest = await drawTallest(first)
  await first.close()
  await log('\nthe largest question:', Math.round(tallest.length * 0.75 / 1024), 'KB of pictures')
  for (const [name, engine] of Object.entries({ chromium, webkit })) for (const [width, height] of [[390, 844], [1440, 900]]) {
    const phone = width === 390
    const mark = `${name} at ${width}`
    let browser
    try {
      browser = await engine.launch()
      const page = await open({ width, height, theme: 'light', hash: '#/work/inbox', on: browser, tallest })
      await page.evaluate(() => {
        globalThis.waits = []
        if (!PerformanceObserver.supportedEntryTypes.includes('event')) return
        new PerformanceObserver(list => { for (const { duration } of list.getEntries()) globalThis.waits.push(duration) })
          .observe({ type: 'event', durationThreshold: 16 })
      })
      const note = async (what) => {
        if (name === 'chromium') {
          const cdp = await page.context().newCDPSession(page)
          await cdp.send('HeapProfiler.collectGarbage')
          await cdp.detach()
        }
        await page.waitForTimeout(2000)
        await log(`${mark}, ${what}:`, held(), 'MB')
      }
      const look = async (drafts) => {
        for (const time of ['first', 'second']) {
          const waits = []
          for (const draft of drafts) waits.push(await waited(page, () => press(page, page.getByRole('button', { name: `${draft}번 보기` }))))
          await log(`${mark}, milliseconds to another draft, the ${time} time:`, waits)
        }
        if (phone) return
        await log(`${mark}, milliseconds until two drafts have traded places:`, await waited(page, async () => {
          await page.keyboard.down('Space')
          await page.waitForTimeout(500)
          await page.keyboard.up('Space')
        }))
      }
      const other = () => waited(page, () => press(page, page.getByRole('button', { name: phone ? '넓은 화면' : '휴대폰' })))

      await note('the board is not open yet')
      await go(page, '#/lanes/addons/design-studio/board?design=slow-bread&round=3')
      await allFetched(page)
      await note('three drafts at two widths')
      await look([2, 3, 1])
      await log(`${mark}, milliseconds to the other width:`, await other())
      await note('looked at')
      await go(page, '#/lanes/addons/design-studio/board?design=tallest&round=1')
      await allFetched(page)
      await note('the largest question')
      await look([2, 3, 4, 5, 1])
      await note('all five looked at')
      await log(`${mark}, milliseconds to the other width:`, await other())
      await look([2, 3, 4, 5, 1])
      await note('the other width of all five looked at')
      await go(page, '#/work/inbox')
      await page.waitForTimeout(10_000)
      await note('left')
    } catch (error) {
      await log('FAILED', 'cost', mark, error.message.split('\n').slice(0, 6).join(' / '))
    } finally {
      await browser?.close()
    }
  }
}
