import assert from 'node:assert/strict'
import { execFileSync } from 'node:child_process'
import { createHash } from 'node:crypto'
import { readFile, writeFile } from 'node:fs/promises'
import { join } from 'node:path'
import { inflateRawSync } from 'node:zlib'

// No package is installed or bundled into the product. Pin the archive,
// verify it and take only the codec binary for the isolated browser.
async function codec() {
  const response = await fetch('https://registry.npmjs.org/zlib-streams/-/zlib-streams-1.5.1.tgz')
  assert.equal(response.status, 200)
  const input = Buffer.from(await response.arrayBuffer())
  assert.equal(createHash('sha512').update(input).digest('base64'),
    'bhOAP6jvAtLJDiVOOh7f3hfPNS1fhtg5pVKijhGKdG+oYhWHzVmGo80k2DKr5ThoaJQYncRflvcY50UoE+B0iw==')
  return execFileSync('tar', ['-xzOf', '-', 'package/dist/zlib-streams.wasm'], { input })
}

function fixtureEntries(bytes) {
  const entries = []
  for (let pos = 0; bytes.readUInt32LE(pos) === 0x04034b50;) {
    assert.equal(bytes.readUInt16LE(pos + 6) & 8, 0)
    assert.equal(bytes.readUInt16LE(pos + 8), 8)
    const packed = bytes.readUInt32LE(pos + 18)
    const size = bytes.readUInt32LE(pos + 22)
    const offset = pos + 30 + bytes.readUInt16LE(pos + 26) + bytes.readUInt16LE(pos + 28)
    const plain = inflateRawSync(bytes.subarray(offset, offset + packed))
    assert.equal(plain.length, size)
    entries.push({ offset, packed, size, hash: createHash('sha256').update(plain).digest('base64') })
    pos = offset + packed
  }
  assert(entries.length)
  return entries
}

export async function compare(bytes, directory, run) {
  const module = await codec()
  const program = module.toString('base64')
  const entries = fixtureEntries(bytes)
  const driver = await readFile(new URL('gp-inflate-browser.js', import.meta.url), 'utf8')
  const info = { archive: bytes.length, program: module.length, entries }
  console.info('GP_EXAMPLE ' + JSON.stringify(info))
  const variants = ['current', 'wasm', 'fflate']
  const cases = []
  // Every order, then its reverse. Each opening has a new context.
  const orders = ['012', '210', '120', '021', '201', '102']
  for (const order of [...orders, ...orders.toReversed()]) {
    for (const index of order) {
      const mode = variants[index]
      const script = '(' + driver + ')(' + JSON.stringify({ mode, entries, program }) + ')'
      const trial = { script, mode, sequence: cases.length, entries, directory }
      await run(trial)
      assert(trial.result)
      cases.push(trial.result)
      console.info('GP_LOAD ' + JSON.stringify(trial.result))
      await writeFile(join(directory, 'gp-load.json'), JSON.stringify({ info, cases }))
    }
  }
}

export async function openAndRead(page, app, trial) {
  const el = name => app.locator('[data-el="' + name + '"]')
  const launch = el('recent').getByRole('button').first()
  await launch.waitFor()
  await page.evaluate(() => document.fonts.ready.then(() => undefined))
  const timing = await app.evaluateHandle(root => {
    const result = {}
    let start
    root.addEventListener('click', event => { start = event.timeStamp }, { capture: true, once: true })
    const observer = new MutationObserver(() => {
      if (start === undefined || !root.querySelector('[data-el=score] svg path') ||
          !root.querySelector('.ms-track-row') || root.querySelector('[data-el=document][aria-busy=true]')) return
      result.ready = performance.now() - start
      observer.disconnect()
      requestAnimationFrame(() => {
        result.first = performance.now() - start
        requestAnimationFrame(() => {
          result.next = performance.now() - start
        })
      })
    })
    observer.observe(root, { subtree: true, childList: true, attributes: true, attributeFilter: ['aria-busy'] })
    return result
  })
  try {
    await launch.click()
    await page.waitForFunction(t => Number.isFinite(t.next) ||
      (!!document.querySelector('.ms-track-row') && !document.querySelector('[data-el=document][aria-busy=true]') &&
       !document.querySelector('[data-el=score] svg path') && !!document.querySelector('.music-studio [data-el=message]')?.innerText), timing)
    const details = await timing.jsonValue()
    assert(Number.isFinite(details.next), await app.innerText().then(s => s.slice(0, 500)))
    const { measurements, hashes } = await page.evaluate(() => window.__resultsGP())
    assert.deepEqual(hashes, trial.entries.map(file => file.hash))
    assert(Number.isFinite(measurements.gpif) && Number.isFinite(measurements.xml))
    const sheet = el('score')
    assert(await sheet.isVisible())
    assert.equal(await el('tracks').locator('.ms-track-row').count(), 12)
    const painted = await sheet.evaluate(host => {
      const box = host.getBoundingClientRect()
      return [...host.querySelectorAll('svg')].some(svg => {
        const r = svg.getBoundingClientRect()
        return r.bottom > box.top && r.top < box.bottom && r.right > box.left && r.left < box.right && svg.querySelector('path')
      })
    })
    assert(painted)
    if (trial.sequence < 3) await sheet.screenshot({ path: join(trial.directory, trial.mode + '-first.png') })
    await el('tracks').locator('.ms-track-row').last().locator('.ms-track-info button').first().click()
    assert.equal(await el('trackName').innerText(), 'Part 12')
    await sheet.locator('svg path').first().waitFor({ state: 'attached' })
    const values = Object.entries({ ...details, ...measurements }).map(([k, v]) => [k, +v.toFixed(2)])
    trial.result = { mode: trial.mode, sequence: trial.sequence, checked: hashes.length, ...Object.fromEntries(values) }
  } catch (e) {
    console.error('GP_OPEN_FAILED', trial.mode, await app.innerText().then(s => s.slice(0, 450)).catch(() => 'No studio'),
      await page.evaluate(async () => await window.__resultsGP?.()).catch(() => null))
    await page.screenshot({ path: join(trial.directory, trial.mode + '-failure.png') }).catch(() => {})
    throw e
  } finally {
    await timing.dispose()
  }
}
