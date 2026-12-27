// Run from dashboard/ with a destination outside the source tree. No application server or credentials.
import assert from 'node:assert/strict'
import { saveGallery } from './lanes-gallery.mjs'
import { cp, mkdir, mkdtemp, rm, writeFile } from 'node:fs/promises'
import { execFileSync } from 'node:child_process'
import { tmpdir } from 'node:os'
import { join, resolve } from 'node:path'
import { chromium, webkit } from 'playwright'
import { build, preview } from 'vite'
import tailwind from '@tailwindcss/vite'
import { checkFlowFrames } from './flow-frames.mjs'

const out = resolve(process.argv[2])
await mkdir(out, { recursive: true })
const dist = await mkdtemp(join(tmpdir(), 'lanes-preview-'))
const report = { commit: process.env.GITHUB_SHA, results: [], failures: [] }
const record = entry => { report.results.push(entry); console.log(JSON.stringify(entry)) }
// Same policy directives as Server_account_console.page_policy on a page
// without a workshop frame. The synthetic nonce is never given to the cards.
const policy = [
  "default-src 'none'", "script-src 'self' 'wasm-unsafe-eval'", "script-src-attr 'none'",
  "style-src 'self' 'nonce-aWRlbnRpY2FsLXRlc3Q='", "style-src-attr 'unsafe-inline'",
  "object-src 'none'", "img-src 'self' data: blob:", "media-src 'self' blob:", "font-src 'self' data:",
  "connect-src 'self'", "base-uri 'none'", "form-action 'none'", "frame-ancestors 'none'",
].join('; ')

async function exercise(page, id, width, height, keepers, flows) {
  await page.setViewportSize({ width, height })
  await page.evaluate(args => window.probe.show(...args), [id, keepers, flows])
  const measured = await page.evaluate(() => window.probe.measure())
  const { boxes, errors, overflow, stage } = measured
  assert.deepEqual(measured.answerable, measured.originalAnswers)
  const visible = boxes.filter(({ box }) => box !== null && box.x >= 0 && box.y >= 0 &&
    box.width > 0 && box.height > 0 && box.x + box.width <= width && box.y + box.height <= height)
  const label = id + '-' + width + '-' + keepers
  const controls = id === 'machine' ? await page.evaluate(() => {
    const root = document.querySelector('#stage').firstElementChild.shadowRoot
    const gaps = [], outside = []
    for (const plate of root.querySelectorAll('.mod.plate')) {
      const number = plate.querySelector('.number')
      if (!number.getClientRects().length || number.innerText === '') continue
      const value = number.getBoundingClientRect()
      const toggle = plate.querySelector('.switch').getBoundingClientRect()
      const jack = plate.querySelector('.jack').getBoundingClientRect()
      gaps.push(Math.min(value.left - toggle.right, jack.left - value.right))
    }
    for (const key of root.querySelectorAll('.key.compact')) {
      const box = key.getBoundingClientRect()
      for (const node of key.querySelectorAll('.face, .count')) {
        if (!node.getClientRects().length) continue
        const child = node.getBoundingClientRect()
        if (child.left < box.left || child.top < box.top || child.right > box.right || child.bottom > box.bottom) {
          outside.push([node.className, child.width, child.height, box.width, box.height])
        }
      }
    }
    return { plates: gaps.length, gap: gaps.length ? Math.min(...gaps) : null, outside }
  }) : null
  record({ label, stage, overflow, errors, visible: visible.length, all: boxes.length, controls, frames: measured.frameTimes })
  const png = await page.screenshot({ path: join(out, label + '.png') })
  assert.deepEqual(errors, [])
  assert.equal(overflow, 0)
  assert.deepEqual(stage, [width, height])
  if (controls) {
    if (controls.gap !== null) assert.ok(controls.gap >= 0, 'switch or socket crosses a figure')
    assert.deepEqual(controls.outside, [])
  }
  if (width === 1600 && keepers === 59) {
    // The catalogue's 16:9 preview, from the synthetic screen only.
    const data = await page.evaluate(async source => {
      const image = new Image()
      image.src = 'data:image/png;base64,' + source
      await image.decode()
      const canvas = document.createElement('canvas')
      canvas.width = 400
      canvas.height = 225
      const c = canvas.getContext('2d')
      c.imageSmoothingQuality = 'high'
      c.drawImage(image, 0, 0, 400, 225)
      return canvas.toDataURL('image/webp', 0.91).split(',')[1]
    }, png.toString('base64'))
    await writeFile(join(out, id + '.webp'), Buffer.from(data, 'base64'))
  }
  if (keepers === 0) return
  if (id === 'machine' && flows > 1) {
    const switches = page.locator('#stage .mod:not(.locked) .switch')
    const first = await switches.nth(0).boundingBox(), next = await switches.nth(1).boundingBox()
    assert.ok(first && next)
    const point = b => [b.x + b.width / 2, b.y + b.height / 2]
    await page.mouse.move(...point(first))
    await page.mouse.down()
    await page.mouse.move(...point(next))
    await page.mouse.up()
    assert.deepEqual(await page.evaluate(() => window.probe.measure().moves), [])
    await page.mouse.click(...point(first))
    const toggled = await page.evaluate(() => window.probe.measure().moves)
    assert.equal(toggled.length, 1)
    assert.equal(toggled[0].on, false)
    record({ label: label + '-switch', toggled })
    if (width === 1040) {
      const keys = visible.filter(item => item.thing.kind === 'keeper')
      const lower = keys.find(({ box: b }) => b.width > 30 && keys.some(({ box: a }) =>
        a.x === b.x && b.y >= a.y + a.height && b.y - a.y - a.height < 3))
      assert.ok(lower, 'no pair of close keys')
      const source = visible.find(i => i.thing.kind === 'flow' && i.thing.id === 'flow-0')
      const a = source.box, b = lower.box
      await page.mouse.move(a.x + a.width / 2, a.y + a.height / 2)
      await page.mouse.down()
      await page.mouse.move(b.x + b.width / 2, b.y + 0.2, { steps: 7 })
      await page.mouse.up()
      const moved = await page.evaluate(() => window.probe.measure().moves.at(-1))
      assert.deepEqual(moved, { from: source.thing, to: lower.thing.id })
      record({ label: label + '-lower-edge', moved, box: b })
    }
  }
  for (const kind of ['ask', 'flow', 'keeper']) {
    const item = visible.find(i => i.thing.kind === kind)
    assert.ok(item, label + ': no visible ' + kind)
    const { thing, box } = item
    const x = box.x + box.width / 2, y = box.y + box.height / 2
    await page.mouse.click(x, y)
    const last = await page.evaluate(() => window.probe.measure().opening.at(-1))
    assert.deepEqual(last, thing, label + ': press on ' + JSON.stringify({ thing, box, last }))
  }
  await page.mouse.move(0, 0)
  const scrollable = await page.evaluate(() => {
    const host = document.querySelector('#stage').firstElementChild
    return !!host?.shadowRoot?.querySelector('.scroll canvas')
  })
  if (!scrollable) return
  const source = visible.find(item => item.thing.kind === 'flow' && item.thing.id === 'flow-0')
  const target = visible.find(item => item.thing.kind === 'keeper')
  if (source && target) {
    const a = source.box, b = target.box
    await page.mouse.move(a.x + a.width / 2, a.y + a.height / 2)
    await page.mouse.down()
    await page.mouse.move(b.x + b.width / 2, b.y + b.height / 2, { steps: 8 })
    await page.mouse.up()
    assert.deepEqual(await page.evaluate(() => window.probe.measure().moves), [{ from: source.thing, to: target.thing.id }])
  }
  const last = boxes.filter(({ thing, box }) => thing.kind === 'keeper' && box).sort((a, b) => b.box.y - a.box.y)[0]
  const area = await page.evaluate(thing => window.probe.reveal(thing), last.thing)
  const y = area.y + area.height / 2
  assert.ok(y >= 0 && y < height)
  if (width === 1040 && area.y !== last.box.y) {
    await page.evaluate(async () => {
      const root = document.querySelector('#stage').firstElementChild.shadowRoot
      root.querySelector('.scroll').scrollTop = 0
      await window.probe.settle()
    })
    await page.mouse.move(area.x + area.width / 2, y)
    const before = await page.evaluate(() => window.probe.measure().pointed)
    assert.notDeepEqual(before, last.thing)
    await page.evaluate(thing => window.probe.reveal(thing), last.thing)
    const after = await page.evaluate(() => window.probe.measure().pointed)
    record({ label: label + '-still-pointer', before, after, target: last.thing })
    assert.deepEqual(after, last.thing)
  }
  await page.mouse.click(area.x + area.width / 2, y)
  assert.deepEqual(await page.evaluate(() => window.probe.measure().opening.at(-1)), last.thing)
  if (area.y !== last.box.y) await page.screenshot({ path: join(out, label + '-end.png') })
  record({ label: label + '-interaction', connect: !!source && !!target, reveal: last.thing, scrolled: last.box.y - area.y })
}

async function groupAddress(page) {
  await page.setViewportSize({ width: 1600, height: 900 })
  await page.evaluate(() => window.probe.show('glass', 4, 2, true))
  const address = page.locator('#stage .sleeper').filter({ hasText: '편집부' })
  const text = await address.locator('.name').boundingBox()
  const face = await address.locator('.face').first().boundingBox()
  assert.ok(text && face)
  await page.screenshot({ path: join(out, 'one-member.png') })
  for (const [box, expected] of [[face, { kind: 'keeper', id: 'morning-editor' }], [text, { kind: 'flow', id: 'flow-0' }]]) {
    await page.mouse.click(box.x + box.width / 2, box.y + box.height / 2)
    const opened = await page.evaluate(() => window.probe.measure().opening.at(-1))
    assert.deepEqual(opened, expected)
    record({ label: 'one-member', box, opened })
  }
}

async function checkList(page) {
  const list = page.getByTestId('lanes-view-flows')
  const root = page.getByTestId('lanes-workflows-root')
  const saved = () => page.evaluate(() => window.tabProbe.chosen())
  const listVisible = async () => {
    await page.locator('[data-testid="lanes-view-flows"][aria-pressed="true"]').waitFor()
    assert.equal(await root.getAttribute('data-look'), null)
  }
  const pictureVisible = async id => {
    await page.locator('[data-workspace="lanes"][data-look="' + id + '"]').waitFor()
    await page.getByTestId('lanes-look').locator('canvas').first().waitFor()
    assert.equal(await saved(), id)
  }
  await page.setViewportSize({ width: 1670, height: 950 })
  await listVisible()
  assert.equal(await saved(), 'list')
  await page.screenshot({ path: join(out, 'initial-list.png') })
  await page.getByTestId('lanes-look-glass').click()
  await pictureVisible('glass')
  await page.getByTestId('lanes-looks').click()
  const picker = page.locator('.lk-looks')
  await picker.waitFor()
  await picker.evaluate(async node => {
    await Promise.all(Array.from(node.querySelectorAll('img'), image => image.decode()))
  })
  await settled(picker)
  const panel = await picker.boundingBox()
  assert.ok(panel.x >= 0 && panel.x + panel.width <= 1670 && panel.y >= 0 && panel.y + panel.height <= 950)
  await page.screenshot({ path: join(out, 'pictures.png') })
  await page.keyboard.press('Home')
  await page.keyboard.press('ArrowRight')
  const focused = () => page.evaluate(() => document.activeElement.getAttribute('data-testid'))
  const at = await focused()
  for (const width of [1320, 1100]) {
    await page.setViewportSize({ width, height: 780 })
    await page.evaluate(() => new Promise(done => requestAnimationFrame(() => requestAnimationFrame(() => done()))))
    const smaller = await picker.boundingBox()
    record({ label: 'picker-resize', width, smaller })
    await page.screenshot({ path: join(out, 'pictures-' + width + '.png') })
    assert.ok(smaller.x >= 0 && smaller.x + smaller.width <= width)
    assert.equal(await focused(), at)
    // Use physical rows rather than importing the grid calculation from the component.
    const tiles = await picker.locator('button').evaluateAll(nodes =>
      nodes.map(n => ({ x: n.offsetLeft, y: n.offsetTop, id: n.getAttribute('data-testid') })))
    const here = tiles.find(t => t.id === at)
    const below = tiles.find(t => t.x === here.x && t.y > here.y)
    if (below) {
      await page.keyboard.press('ArrowDown')
      assert.equal(await focused(), below.id)
      await page.keyboard.press('ArrowUp')
      assert.equal(await focused(), at)
    }
  }
  await page.setViewportSize({ width: 1670, height: 950 })
  await page.getByTestId('lanes-look-ink').click()
  await pictureVisible('ink')
  for (const [width, height] of [[980, 800], [390, 844]]) {
    await page.setViewportSize({ width, height })
    await listVisible()
    assert.equal(await saved(), 'ink')
    const overflow = await page.evaluate(() => document.documentElement.scrollWidth - innerWidth)
    record({ label: 'list-' + width, overflow, saved: await saved() })
    assert.equal(overflow, 0)
  }
  await page.setViewportSize({ width: 1670, height: 950 })
  await pictureVisible('ink')
  await list.click()
  await listVisible()
  await page.reload()
  await listVisible()
  assert.equal(await saved(), 'list')
  record({ label: 'tab', initial: 'list', chosen: 'glass', restored: 'ink', reload: 'list', panel })
}

// Feed updates only through the tab's GraphQL read, keeping the same mounted canvas and roster.
async function watchTurns(page, engine, id) {
  const canvas = page.locator('[data-look="'+id+'"] .lk-stage .scroll canvas')
  record({label: engine+'-'+id+'-mount', ...await canvas.evaluate(el => {
    window.mountedDrawing = el
    window.lastPixels = null
    window.sceneSize = () => {
      const root = el.getRootNode().host.closest('.ln-root')
      return { canvas:[el.width,el.height], stage:root.querySelector('.lk-stage').clientHeight,
        childHeights:[...root.children].map(n=>[n.className,n.offsetHeight]), root:root.clientHeight,
        bar:root.querySelector('.ln-hero').offsetHeight, dpr:devicePixelRatio }
    }
    return window.sceneSize()
  })})
  // A visible canvas may still have the previous layout's backing store.
  // Begin the data-only comparison once the toolbar is the only sibling
  // taking up space and the initial ResizeObserver delivery has been drawn.
  await page.evaluate(async () => { await document.fonts.ready })
  await page.waitForFunction(() => {
    const { canvas, stage, root, bar, dpr } = window.sceneSize()
    return stage === root - bar && canvas[1] === Math.round(stage * dpr)
  }, undefined, { timeout: 7000 })
  const team = ['morning-editor', 'valley-editor', 'blue-reader']
  const readings = []
  for (const [active, missing, count] of [
    ['morning-editor', null, '1'], [null, 'morning-editor', '—'], ['valley-editor', 'morning-editor', '1+'],
    ['valley-editor', null, '1'], [null, null, '0'], ['morning-editor', null, '1'],
  ]) {
    const reads = readings.length ? await page.evaluate(async ([active, missing]) => {
      window.observedTexts.delete(window.mountedDrawing)
      return window.tabProbe.refreshTurns(active, missing)
    }, [active, missing]) : 0
    const expected = '실행 '+count+' / 3명'
    await page.waitForFunction(value => window.observedTexts.get(window.mountedDrawing)?.some(t => t.word === value), expected, { timeout: 7000 })
    const image = await canvas.evaluate((el, names) => {
      const labels = window.observedTexts.get(el)
      const pixels = el.getContext('2d').getImageData(0,0,el.width,el.height).data
      const before = window.lastPixels
      let changed = 0
      if (before) for (let i=0; i<pixels.length; i+=4) {
        if (pixels[i]!==before[i] || pixels[i+1]!==before[i+1] || pixels[i+2]!==before[i+2]) changed++
      }
      window.lastPixels = pixels
      return { same: el===window.mountedDrawing, size:[el.width,el.height], changed, layout:window.sceneSize(),
        names:names.map(name => labels.findLast(t => t.word===name)) }
    }, team)
    record({label:engine+'-'+id+'-roster',active,missing,reads,expected,...image})
    assert.ok(image.same && image.names.every(Boolean))
    if (readings.length) {
      assert.ok(reads>0 && image.changed>0)
      assert.deepEqual(image.names,readings[0].names)
      assert.deepEqual(image.size,readings[0].size)
    }
    if (engine === 'chromium') await page.screenshot({path:join(out,id + '-turn-' + readings.length + '.png')})
    readings.push(image)
  }
}

async function checkLodge(page, engine) {
  await page.setViewportSize({width:1220,height:730})
  await page.evaluate(()=>window.probe.show('lodge',12,5))
  const scenes=[]
  for(const id of [null, 'flow-4', 'flow-2', null]) {
    const m=await page.evaluate(id=>window.probe.undelivered(id),id)
    assert.deepEqual(m.errors,[])
    assert.equal(m.overflow,0)
    const first=m.boxes.filter(b=>b.thing.kind==='flow').sort((a,b)=>a.box.y-b.box.y)[0]
    const seat=m.boxes.find(b=>b.thing.kind==='keeper')
    const {x,y,width,height}=first.box
    if(scenes.length) {
      assert.deepEqual(first.box,scenes[0].position)
      assert.deepEqual(seat.box,scenes[0].keeper)
    }
    await page.mouse.click(x+width/2,y+height/2)
    const opened=await page.evaluate(()=>window.probe.measure().opening.at(-1))
    assert.deepEqual(opened,{kind:'flow',id:id??'flow-0'})
    await page.mouse.move(0,0)
    await page.evaluate(()=>window.probe.settle())
    if(engine==='chromium')await page.screenshot({path:join(out,'lodge-signal-'+scenes.length+'.png')})
    scenes.push({id,position:first.box,keeper:seat.box,opened})
  }
  record({label:engine+'-lodge-priority',scenes})
}

async function instrumentChoice(root) {
  await root.evaluate(node => {
    window.observedTexts = new WeakMap()
    const clear = CanvasRenderingContext2D.prototype.clearRect
    CanvasRenderingContext2D.prototype.clearRect = function() {
      window.observedTexts.delete(this.canvas)
      return clear.apply(this,arguments)
    }
    const text = CanvasRenderingContext2D.prototype.fillText
    CanvasRenderingContext2D.prototype.fillText = function(word, x, y) {
      if (this.canvas.closest('.page')) {
        const labels = window.observedTexts.get(this.canvas) ?? []
        labels.push({ word, x, y })
        window.observedTexts.set(this.canvas, labels)
      }
      return text.apply(this,arguments)
    }
    window.seenPictures = []
    window.gpuCalls = []
    const make = HTMLCanvasElement.prototype.getContext
    HTMLCanvasElement.prototype.getContext = function(context) {
      if (context === 'webgl' || context === 'webgl2') window.gpuCalls.push(context)
      return make.apply(this, arguments)
    }
    new MutationObserver(records => {
      for (const record of records) if (node.dataset.look) window.seenPictures.push(node.dataset.look)
    }).observe(node, {attributes:true, attributeFilter:['data-look']})
  })
}

async function checkObservedTime(page, engine) {
  await page.setViewportSize({width:1100,height:780})
  const root = page.getByTestId('lanes-workflows-root')
  await instrumentChoice(root)
  await page.getByRole('button',{name:'그림 선택'}).click()
  await page.getByTestId('lanes-look-dusk').click()
  const canvas = page.locator('[data-look="dusk"] .lk-stage .scroll canvas')
  await canvas.waitFor()
  await canvas.evaluate(el => { window.mountedDrawing=el })
  const paints = count => page.waitForFunction(count => {
    const labels = window.observedTexts.get(window.mountedDrawing)
    return labels && labels.some(l => l.word === '실행 '+count+' / 3명')
      && labels.some(l => l.word === 'morning-editor')
  },count,{timeout:7000})
  await paints('1')
  const spot = await canvas.evaluate(el => {
    const {x,y} = window.observedTexts.get(el).findLast(t=>t.word === 'morning-editor')
    return { x, y }
  })
  await canvas.click({position:spot})
  const card = page.getByRole('dialog',{ name:'morning-editor', exact:true })
  const timer = card.getByRole('timer')
  await timer.waitFor()
  await settled(card)
  const before = await page.evaluate(() => window.tabProbe.interrupt())
  await page.getByTestId('lanes-look-line').waitFor()
  await page.waitForFunction(n=>window.tabProbe.turnsSeen()>n && window.tabProbe.hasNewTurns(),before,{timeout:5000})
  const afterGap = await page.evaluate(()=>window.tabProbe.turnsSeen())
  const clear = () => canvas.evaluate(el=>window.observedTexts.delete(el))
  const measure = async phase => {
    const data = await card.evaluate(el=>{
      const bounds = el.getBoundingClientRect()
      return {timer:el.querySelector('[role=timer]')?.textContent ?? null,
        overflow:el.scrollWidth-el.clientWidth, width:bounds.width, height:bounds.height,
        visible:bounds.left>=0 && bounds.top>=0 && bounds.right<=innerWidth && bounds.bottom<=innerHeight,
        reads:window.tabProbe.turnsSeen(),lost:window.tabProbe.interrupted(),
        drawing:window.mountedDrawing.isConnected}
    })
    record({label:engine+'-gap-'+phase,...data})
    if (engine==='chromium') await page.screenshot({path:join(out,'gap-'+phase+'.png')})
    assert.ok(data.visible && data.drawing && data.lost)
    assert.equal(data.overflow,0)
    return data
  }
  await paints('1')
  // A fresh listing advances the scene's clock while the original turn stays put.
  await clear()
  await page.evaluate(()=>{window.tabProbe.moveTime(1);return window.tabProbe.refreshListing()})
  await paints('1')
  const held = await measure('held')
  assert.ok(held.timer)
  await clear()
  await page.evaluate(()=>window.tabProbe.moveTime(1860))
  await paints('1')
  const later = await measure('later')
  await clear()
  await page.evaluate(()=>window.tabProbe.refreshListing())
  await paints('1')
  const listing = await measure('listing')
  assert.equal(later.reads,afterGap)
  assert.equal(listing.reads,afterGap)
  assert.equal(later.timer,held.timer)
  assert.equal(listing.timer,held.timer)
  await clear()
  const refreshed = await page.evaluate(()=>window.tabProbe.refreshTurns('morning-editor',null))
  await paints('1')
  await page.waitForFunction(value => {
    const timer = document.querySelector('[role=dialog] [role=timer]')
    return timer && timer.textContent !== value
  }, held.timer, {timeout:5000})
  const newer = await measure('read')
  assert.ok(refreshed>0 && newer.reads>listing.reads && newer.timer && newer.timer!==listing.timer)
  await clear()
  await page.evaluate(()=>window.tabProbe.refreshTurns(null,'morning-editor'))
  await paints('—')
  await timer.waitFor({ state:'hidden' })
  assert.equal((await measure('unread')).timer,null)
  await clear()
  await page.evaluate(()=>window.tabProbe.refreshTurns(null,null))
  await paints('0')
  assert.equal((await measure('idle')).timer,null)
}

async function chooseDirectly(page, engine) {
  await page.setViewportSize({width:1100,height:780})
  const list = page.getByTestId('lanes-view-flows')
  const root = page.getByTestId('lanes-workflows-root')
  const toggle = page.getByRole('button',{ name: '그림 선택' })
  await toggle.waitFor()
  const area = await toggle.boundingBox()
  assert.ok(area.width >= 24 && area.height >= 24)
  await instrumentChoice(root)
  await toggle.click()
  await page.locator('.lk-looks').waitFor()
  await page.keyboard.press('End')
  const last = await page.evaluate(() => document.activeElement.getAttribute('data-testid'))
  assert.equal(last, 'lanes-look-dusk')
  await page.keyboard.press('Escape')
  assert.equal(await toggle.evaluate(node => node === document.activeElement), true)
  assert.equal(await list.getAttribute('aria-pressed'), 'true')
  assert.equal(await page.evaluate(() => window.tabProbe.chosen()),'list')
  await toggle.click()
  await page.getByTestId('lanes-look-quiet').click()
  await page.locator('[data-look="quiet"] .lk-stage .scroll canvas').waitFor()
  assert.equal(await page.getByTestId('lanes-look-line').count(),0)
  const gallery = page.locator('.lk-looks')
  await gallery.waitFor({state:'hidden'})
  try { await watchTurns(page,engine,'quiet') }
  catch (error) { report.failures.push(engine+' quiet roster: '+error.message); console.error(error) }
  if (engine === 'chromium') await page.screenshot({path:join(out,'direct-quiet.png')})
  await list.click()
  await toggle.waitFor()
  await toggle.click()
  assert.equal(await page.evaluate(() => document.activeElement.getAttribute('data-testid')), 'lanes-look-quiet')
  await page.keyboard.press('End')
  await page.keyboard.press('Enter')
  await page.locator('[data-look="dusk"] .lk-stage .scroll canvas').waitFor()
  await gallery.waitFor({state:'hidden'})
  try { await watchTurns(page,engine,'dusk') }
  catch (error) { report.failures.push(engine+' dusk roster: '+error.message); console.error(error) }
  if (engine === 'chromium') await page.screenshot({path:join(out,'direct-dusk.png')})
  for (const [width,height] of [[980,780],[390,844],[1100,780]]) {
    await page.setViewportSize({width,height})
    if (width < 1040) await page.locator('[data-testid="lanes-view-flows"][aria-pressed="true"]').waitFor()
    else await page.locator('[data-look="dusk"] .lk-stage .scroll canvas').waitFor()
    assert.equal(await page.evaluate(() => window.tabProbe.chosen()), 'dusk')
  }
  const data = await page.evaluate(() => ({ gpu:window.gpuCalls, pictures:window.seenPictures,
    saved: window.tabProbe.chosen(), overflow:document.documentElement.scrollWidth - innerWidth }))
  record({ label:engine + '-direct',area,last,...data })
  assert.equal(data.overflow,0)
  assert.deepEqual(data.gpu, [])
  assert.deepEqual([...new Set(data.pictures)], ['quiet','dusk'])
  await page.reload()
  await page.locator('[data-look="dusk"] .lk-stage .scroll canvas').waitFor()
  // Return to the bottom tile from a landscape desktop window that needs the list.
  await page.setViewportSize({ width:780, height:512 })
  await page.locator('[data-testid="lanes-view-flows"][aria-pressed="true"]').waitFor()
  await page.getByTestId('lanes-looks').click()
  await page.locator('.lk-looks').waitFor()
  for (const [width, height] of [[780,512], [1050,620], [780,512]]) {
    await page.setViewportSize({ width, height })
    await page.evaluate(() => new Promise(done => requestAnimationFrame(() => requestAnimationFrame(() => done()))))
    const result = await page.evaluate(() => {
      const active = document.activeElement
      const menu = document.querySelector('.lk-looks')
      const box = el => {
        const {left,top,right,bottom,width,height} = el.getBoundingClientRect()
        return {left,top,right,bottom,width,height}
      }
      return { id:active.getAttribute('data-testid'), selected:window.tabProbe.chosen(), panel:box(menu), tile:box(active),
        bar:box(menu.offsetParent), anchor:box(menu.parentElement), style:menu.getAttribute('style'),
        extra:menu.scrollWidth - menu.clientWidth, scrollTop:menu.scrollTop, outer:window.scrollY }
    })
    record({label:engine+'-picker-'+width, ...result})
    const {panel,tile} = result
    assert.equal(result.id, 'lanes-look-dusk')
    assert.equal(result.selected,'dusk')
    assert.ok(panel.left >= 0 && panel.right <= width && panel.bottom <= height)
    assert.ok(panel.left >= result.bar.left && panel.right <= result.bar.right)
    assert.ok(tile.top >= panel.top && tile.bottom <= panel.bottom)
    assert.equal(result.extra,0)
    if (engine === 'chromium') await page.screenshot({path:join(out, 'picker-'+width+'.png')})
  }
  await page.keyboard.press('Escape')
  await page.locator('.lk-looks').waitFor({state:'hidden'})
  assert.equal(await page.evaluate(() => window.tabProbe.chosen()),'dusk')
}

// Loading a card stylesheet can replace its entrance animation. A cancelled
// animation's finished promise rejects even when the same dialog remains.
// Wait for the current animations on that same live node.
async function settled(locator) {
  const node = await locator.elementHandle()
  try {
    await locator.page().waitForFunction(el => {
      if (!el.isConnected) throw new Error('measured node left the document')
      return el.getAnimations().every(animation => !animation.pending && animation.playState !== 'running')
    }, node)
    assert.ok(await locator.evaluate((current, expected) => current === expected, node))
  } finally { await node.dispose() }
}

async function keyboard(page, ids) {
  await page.setViewportSize({ width: 1380, height: 780 })
  const prevSheets = await page.evaluate(() => document.adoptedStyleSheets.length)
  await page.getByTestId('lanes-look-glass').click()
  const frame = page.getByTestId('lanes-look')
  const chooser = page.getByTestId('lanes-looks')
  for (const id of ids) {
    await chooser.click()
    const tile = page.getByTestId('lanes-look-' + id)
    const name = await tile.locator('span').innerText()
    await tile.click()
    await page.keyboard.press('Escape')
    await page.waitForFunction(({ id, name }) => {
      const root = document.querySelector('[data-testid="lanes-look"]')
      return window.tabProbe.chosen() === id && root?.getAttribute('aria-label') === name &&
        root.querySelector('.lk-stage')?.firstElementChild?.shadowRoot?.querySelector('canvas')
    }, { id, name })
    if (id === 'glass' || id === 'ink') await frame.locator('.lk-stage canvas').first().waitFor({state:'visible'})
    const walk = frame.getByRole('listbox')
    await walk.locator('[role="option"]').first().waitFor({ state: 'attached' })
    await walk.focus()
    await page.keyboard.press('End')
    const selected = await walk.evaluate(node => {
      const option = document.getElementById(node.getAttribute('aria-activedescendant'))
      return option?.textContent
    })
    await page.keyboard.press('Enter')
    const card = frame.locator('[role="dialog"][data-kind="keeper"]')
    await card.waitFor()
    const actual = await card.getAttribute('aria-label')
    assert.ok(actual && selected?.includes(actual))
    await settled(card)
    assert.equal(await card.getAttribute('aria-label'), actual)
    const bounds = await card.boundingBox()
    assert.ok(bounds.x >= 0 && bounds.y >= 0 && bounds.x + bounds.width <= 1380 && bounds.y + bounds.height <= 780)
    const edge = await card.evaluate(el => {
      const style = getComputedStyle(el)
      return { border: style.borderLeft, radius: style.borderTopLeftRadius, overflow: el.scrollWidth - el.clientWidth }
    })
    assert.equal(edge.overflow, 0)
    assert.equal(await page.evaluate(() => document.adoptedStyleSheets.length), prevSheets + 1)
    await page.screenshot({ path: join(out, id + '-keeper-card.png') })
    await page.keyboard.press('Escape')
    await card.waitFor({ state: 'detached' })
    assert.ok(await walk.evaluate(node => document.activeElement === node))
    record({ label: id + '-keyboard', actual, bounds, edge })
  }
}

async function distinguishChoices(page, engine, choice) {
  const bySender = choice === 'sender'
  const view = bySender ? 'quiet' : 'dusk'
  await page.setViewportSize({width:1100,height:720})
  await page.getByRole('button',{ name:'그림 선택' }).click()
  await page.getByTestId('lanes-look-' + view).click()
  const frame = page.getByTestId('lanes-look')
  const walk = frame.getByRole('listbox')
  await frame.locator('.lk-stage canvas').first().waitFor({state:'visible'})
  await walk.getByRole('option',{ name:/편집부 새 소식/ }).waitFor({ state:'attached' })
  await walk.focus()
  await page.keyboard.press('Home')
  await page.keyboard.press('Enter')
  const card = frame.getByRole('dialog')
  await card.getByRole('button',{ name:'Keeper 잇기' }).click()
  const search = card.getByRole('textbox')
  await search.fill('valley-editor')
  await search.press('Enter')
  const options = card.locator('.lk-senders')
  await options.waitFor()
  assert.deepEqual(await page.evaluate(() => window.tabProbe.writes), [])
  assert.equal(await options.getByRole('button').count(), 2)
  const chosen = bySender
    ? options.locator('section').filter({has:page.getByText('addon:desk/orbit',{exact:true})}).getByRole('button')
    : options.getByRole('button',{ name:/작성자 본인 제외/ })
  await chosen.waitFor()
  await settled(card)
  const layout = await card.evaluate(node => {
    const {width,height,left,right,top,bottom}=node.getBoundingClientRect()
    return {width,height,left,right,top,bottom,extra:node.scrollWidth-node.clientWidth,
      headers:[...node.querySelectorAll('.lk-senders h3')].map(e=>e.innerText)}
  })
  record({label:engine+'-choice-'+choice,layout})
  assert.ok(layout.left>=0 && layout.right<=1100 && layout.top>=0 && layout.bottom<=720 && layout.extra===0)
  if (engine === 'chromium') await page.screenshot({path:join(out,'choice-'+choice+'.png')})
  await chosen.click()
  await page.waitForFunction(()=>window.tabProbe.writes.length>0,undefined,{timeout:5000})
  const writes=await page.evaluate(() => window.tabProbe.writes)
  record({label:engine+'-save-'+choice,writes})
  assert.deepEqual(writes,[[bySender?'addon:desk/orbit.out.new':'domain:tasks.out.task_done',
    'keeper:valley-editor.in.inbox',String(!bySender)]])
}

async function changeReceiver(page) {
  await page.setViewportSize({ width: 1240, height: 682 })
  await page.getByTestId('lanes-look-glass').click()
  const frame = page.getByTestId('lanes-look')
  const walk = frame.getByRole('listbox')
  await frame.locator('.lk-stage canvas').first().waitFor({ state: 'visible' })
  await walk.getByRole('option', { name: /편집부 새 소식/ }).waitFor({ state: 'attached' })
  await walk.focus()
  await page.keyboard.press('Home')
  await page.keyboard.press('Enter')
  const card = frame.locator('[data-kind="flow"][role="dialog"]')
  const start = card.getByRole('button', { name: '받는 곳 옮기기' })
  await start.waitFor()
  const check = async label => {
    const geometry = await card.evaluate(node => {
      const { x, y, width, height } = node.getBoundingClientRect()
      return { x, y, width, height, overflow: node.scrollWidth - node.clientWidth }
    })
    record({ label, geometry })
    await page.screenshot({ path: join(out, label + '.png') })
    assert.equal(geometry.overflow, 0)
    assert.ok(geometry.x >= 0 && geometry.y >= 0 && geometry.x + geometry.width <= 1240 && geometry.y + geometry.height <= 682)
  }
  await check('before-move')
  await start.press('Enter')
  const from = card.getByRole('combobox')
  await from.waitFor()
  assert.equal(await from.inputValue(), '')
  assert.ok(await from.evaluate(node => document.activeElement === node))
  await check('choose-original')
  await from.selectOption('group:press')
  await page.keyboard.press('Tab')
  const search = card.getByRole('textbox')
  assert.ok(await search.evaluate(node => document.activeElement === node))
  await search.fill('editor')
  await search.press('Enter')
  assert.deepEqual(await page.evaluate(() => window.tabProbe.writes), [])
  await check('choose-receiver')
  await search.fill('morning-editor')
  await search.press('Enter')
  const undo = frame.getByRole('button', { name: '되돌리기' })
  await undo.waitFor()
  await check('confirm-move')
  const moved = await page.evaluate(() => window.tabProbe.writes)
  assert.deepEqual(moved, [['keeper:blue-reader.in.inbox', 'keeper:morning-editor.in.inbox']])
  await page.screenshot({ path: join(out, 'after-move.png') })
  await undo.click()
  await page.waitForFunction(() => window.tabProbe.writes.length >= 2)
  const restored = await page.evaluate(() => window.tabProbe.writes)
  assert.deepEqual(restored, [...moved, ['keeper:blue-reader.in.inbox', 'group:press.in.broadcast']])
  record({ label: 'move-and-undo', restored })
}

async function examineBelow(page, card, phase) {
  const rects = await card.evaluate(node => {
    const bounds = element => {
      const { x, y, width, height } = element.getBoundingClientRect()
      return [x, y, width, height]
    }
    const [x, y, w, h] = bounds(node)
    const layers = document.elementsFromPoint(x + w/2, y + h + 32).map(e => [e.tagName, String(e.className).slice(0,36)])
    const canvas = node.closest('.lk-frame').querySelector('.lk-stage').firstElementChild.shadowRoot.querySelector('canvas')
    const header = node.querySelector('.lk-head')
    const [ax,ay,aw,ah] = bounds(canvas)
    const [hx,hy,hw,hh] = bounds(header)
    const mirrored = [hx, ay + ah - (hy - ay) - hh, hx + hw, ay + ah - (hy - ay)]
    return { x, y, w, h, foot: bounds(node.querySelector('.lk-foot')), layers,
      header: bounds(header), color: getComputedStyle(header).backgroundColor,
      canvas: [ax,ay,aw,ah], mirrored, alpha: canvas.getContext('webgl2').getContextAttributes().alpha,
      overflow: node.scrollHeight - node.clientHeight, transform: getComputedStyle(node).transform }
  })
  const png = await page.screenshot({ path: join(out, 'below-' + phase + '.png') })
  const pixels = await page.evaluate(async ({ png, rect }) => {
    const image = new Image()
    image.src = 'data:image/png;base64,' + png
    await image.decode()
    const canvas = document.createElement('canvas')
    canvas.width = image.width
    canvas.height = image.height
    const c = canvas.getContext('2d')
    c.drawImage(image, 0, 0)
    const row = Math.ceil(rect.y + rect.h)
    const height = canvas.height - row
    const data = c.getImageData(0, row, canvas.width, height).data
    let n=0, x0=canvas.width, y0=canvas.height, x1=-1, y1=-1
    for (let j=0;j<height;j++) for (let i=0;i<canvas.width;i++) {
      const start = 4*(j*canvas.width+i)
      if (data[start+3] === 255) continue
      n++
      x0=Math.min(i,x0); x1=Math.max(i,x1); y0=Math.min(j+row,y0); y1=Math.max(j+row,y1)
    }
    return { n, rect: n ? [x0,y0,x1+1,y1+1] : null }
  }, { png: png.toString('base64'), rect: rects })
  record({ label: 'below-' + phase, ...rects, pixels })
  return pixels
}

async function checkCards(page, engine, variant) {
  await page.setViewportSize({ width: 1460, height: 932 })
  if (variant?.context) await page.evaluate(options => {
    const get = HTMLCanvasElement.prototype.getContext
    HTMLCanvasElement.prototype.getContext = function(kind, params) {
      return get.call(this, kind, kind === 'webgl2' ? { ...params, ...options } : params)
    }
  }, variant.context)
  if (variant?.css) await page.evaluate(css => {
    const sheet = new CSSStyleSheet()
    sheet.replaceSync(css)
    document.adoptedStyleSheets = [...document.adoptedStyleSheets, sheet]
  }, variant.css)
  const initial = await page.evaluate(() => document.adoptedStyleSheets.length)
  const frame = page.getByTestId('lanes-look')
  const walk = frame.getByRole('listbox')
  const open = async () => {
    await walk.getByRole('option', { name: /편집부 새 소식/ }).waitFor({ state: 'attached' })
    await walk.focus()
    await page.keyboard.press('Home')
    await page.keyboard.press('Enter')
    const card = frame.locator('[data-kind="flow"][role="dialog"]')
    await card.waitFor()
    return card
  }
  const style = locator => locator.evaluate(node => {
    const css = getComputedStyle(node)
    return { fill: css.backgroundImage, color: css.backgroundColor, radius: css.borderTopLeftRadius,
      edge: css.borderLeftWidth, family: css.fontFamily, width: node.clientWidth, height: node.clientHeight }
  })
  // Playwright WebKit inserts a temporary <style> while capturing a screenshot.
  // Keep this context free of both the capture and its policy violation.
  const screenshot = async suffix => {
    if (engine === 'chromium') await page.screenshot({ path: join(out, engine + '-csp-' + suffix + '.png') })
  }
  const sheets = () => page.evaluate(() => document.adoptedStyleSheets.length)
  await page.getByTestId('lanes-look-glass').click()
  await page.waitForFunction(n => document.adoptedStyleSheets.length === n + 1, initial)
  await frame.locator('.lk-stage canvas').first().waitFor({ state: 'visible' })
  const glass = await open()
  const older = glass.locator('.lk-bars i:nth-last-child(2)')
  const last = glass.locator('.lk-bars i:last-child b')
  await older.waitFor()
  const before = await style(older.locator('b')), now = await style(last), windowCard = await style(glass)
  if (variant?.name === 'trace') await examineBelow(page, glass, 'before')
  await older.hover()
  await settled(older.locator('b'))
  if (variant) {
    const pixels = await examineBelow(page, glass, variant.name)
    if (variant.name === 'trace') {
      assert.equal(pixels.n, 0, 'transparent pixels below the composited glass card')
      await page.mouse.move(1, 1)
      await settled(older.locator('b'))
      await examineBelow(page, glass, 'unhover')
      await page.keyboard.press('Escape')
      await glass.waitFor({ state: 'hidden' })
      await page.screenshot({ path: join(out, 'below-closed.png') })
    }
    return
  }
  const after = await style(older.locator('b'))
  record({ label: engine + '-glass-csp', windowCard, before, now, after, sheets: await sheets() - initial })
  await screenshot('glass')
  assert.equal(windowCard.edge, '7px')
  assert.notEqual(before.fill, 'none')
  assert.equal(now.fill, 'none')
  assert.equal(after.fill, 'none')
  assert.equal(now.color, after.color)
  await page.keyboard.press('Escape')
  await glass.waitFor({state: 'hidden'})
  await page.getByTestId('lanes-looks').click()
  const tile = page.getByTestId('lanes-look-machine')
  const title = await tile.locator('span').innerText()
  await tile.click()
  await page.keyboard.press('Escape')
  await page.waitForFunction(name => document.querySelector('.lk-frame')?.getAttribute('aria-label') === name, title)
  const machine = await open()
  const change = machine.getByRole('button', { name: '받는 곳 옮기기' })
  await page.mouse.move(1, 1)
  const regular = await style(change), machineCard = await style(machine)
  await change.hover()
  await settled(change)
  const hover = await style(change)
  record({ label: engine + '-machine-csp', machineCard, regular, hover, sheets: await sheets() - initial })
  await screenshot('machine')
  assert.equal(machineCard.radius, '24px')
  assert.notEqual(regular.fill, hover.fill)
  assert.equal(await sheets(), initial + 1)
  const module = frame.locator('.lk-stage .mod').first()
  const attached = await module.elementHandle()
  const dialog = await machine.elementHandle()
  const access = async on => {
    await page.evaluate(value => window.tabProbe.writeAccess(value), on)
    await frame.locator(on ? '.lk-stage .mod:not(.locked)' : '.lk-stage .mod.locked').first().waitFor()
    await change.waitFor({state:on ? 'visible' : 'hidden'})
    const card = await machine.boundingBox()
    const bounds = await module.boundingBox()
    const original = await attached.evaluate(node => node.isConnected)
    const kept = await dialog.evaluate(node => node.isConnected)
    const writes = await page.evaluate(() => window.tabProbe.writes)
    const switches = await machine.getByRole('switch').count()
    const overflow = await machine.evaluate(node => node.scrollWidth - node.clientWidth)
    record({label:engine + (on ? '-restored-write' : '-read-only'),original,kept,bounds,card,switches,overflow,writes})
    assert.ok(original && kept && card && bounds)
    assert.equal(switches, on ? 1 : 0)
    assert.deepEqual(writes, [])
    assert.equal(overflow,0)
    assert.ok(card.y >= 0 && card.y + card.height <= 932)
    await screenshot(on ? 'restored-write' : 'read-only')
  }
  await access(false)
  await access(true)
  await page.keyboard.press('Escape')
  await machine.waitFor({state: 'hidden'})
  await page.getByTestId('lanes-view-flows').click()
  await page.waitForFunction(n => document.adoptedStyleSheets.length === n, initial)
  assert.deepEqual(await page.evaluate(() => window.tabProbe.writes), [])
}

async function isolated(browser, url, exercisePage) {
  const context = await browser.newContext({ reducedMotion: 'reduce', locale: 'ko-KR' })
  try {
    const page = await context.newPage()
    page.setDefaultTimeout(16000)
    page.on('pageerror', err => report.failures.push(err.message))
    await page.route('**/*', route => new URL(route.request().url()).origin === url.origin ? route.continue() : route.abort())
    await page.addInitScript(() => {
      window.deniedStyles = []
      document.addEventListener('securitypolicyviolation', event => {
        if (event.effectiveDirective.startsWith('style-src')) window.deniedStyles.push([event.effectiveDirective, event.blockedURI])
      })
    })
    const response = await page.goto(url.href)
    assert.equal(await response.headerValue('content-security-policy'), policy)
    await page.waitForFunction(() => window.probe || window.tabProbe)
    const value = await exercisePage(page)
    assert.deepEqual(await page.evaluate(() => window.deniedStyles), [])
    return value
  } catch (error) {
    const page = context.pages()[0]
    if (page) {
      console.log('policy blocks', await page.evaluate(() => window.deniedStyles).catch(() => null))
      await page.screenshot({ path: join(out, browser.browserType().name() + '-failure-' + report.results.length + '.png') }).catch(() => {})
    }
    throw error
  } finally { await context.close() }
}

async function viewOnly(page, id) {
  await page.setViewportSize({ width: 1304, height: 730 })
  await page.evaluate(id => window.probe.show(id, 4, 2, false, true), id)
  const { editable, originalWritable, answerable, originalAnswers, extraStyles, errors, boxes } = await page.evaluate(() => window.probe.measure())
  assert.ok(originalWritable)
  assert.deepEqual(editable, [])
  assert.equal(originalAnswers.length, 2)
  assert.deepEqual(answerable, [])
  assert.deepEqual(errors, [])
  assert.equal(extraStyles, 0)
  const source = boxes.find(i => i.thing.kind === 'flow' && i.box)
  const target = boxes.find(i => i.thing.kind === 'keeper' && i.box)
  assert.ok(source && target)
  const { box: a } = source, { box: b } = target
  await page.mouse.move(a.x + a.width / 2, a.y + a.height / 2)
  await page.mouse.down()
  await page.mouse.move(b.x + b.width / 2, b.y + b.height / 2, { steps: 6 })
  assert.equal(await page.locator('#stage .pulling').count(), 0)
  await page.mouse.up()
  await page.mouse.click(b.x + b.width / 2, b.y + b.height / 2)
  const result = await page.evaluate(() => window.probe.measure())
  assert.deepEqual(result.opening, [target.thing])
  assert.deepEqual(result.moves, [])
  record({ label: id + '-viewer', originalWritable, editable, answerable, originalAnswers, extraStyles, opened: target.thing })
  // Same host, and now no source for flows at all. The people still open.
  await page.evaluate(id => window.probe.show(id, 4, 0, false, true, true), id)
  const next = await page.evaluate(() => window.probe.measure())
  assert.deepEqual(next.errors, [])
  assert.equal(next.extraStyles, 0)
  assert.equal(next.boxes.filter(e => e.thing.kind === 'flow').length, 0)
  const item = next.boxes.find(i => i.thing.kind === 'keeper' && i.box &&
    i.box.y >= 0 && i.box.y + i.box.height <= next.stage[1])
  assert.ok(item)
  await page.mouse.click(item.box.x + item.box.width / 2, item.box.y + item.box.height / 2)
  const missing = await page.evaluate(() => window.probe.measure())
  assert.deepEqual(missing.opening, [item.thing])
  assert.deepEqual(missing.moves, [])
  record({ label: id + '-no-source', opened: item.thing, overflow: missing.overflow })
}

async function capturedRelease(page, id) {
  await page.setViewportSize({width:1040,height:640})
  await page.evaluate(async id => {
    const stage = document.getElementById('stage')
    stage.style.bottom = '136px'
    await window.probe.show(id, 140, 45)
  }, id)
  const {boxes, stage} = await page.evaluate(() => window.probe.measure())
  assert.equal(stage[1],504)
  const source = boxes.find(t => t.thing.kind === 'flow' && t.thing.id === 'flow-0')
  const last = boxes.filter(t => t.thing.kind === 'keeper' && t.box).sort((a,b) => b.box.y-a.box.y)[0]
  const x = source.box.x+source.box.width/2, y=source.box.y+source.box.height/2
  assert.ok(y>0 && y<stage[1])
  const canvas = page.locator('#stage .scroll canvas')
  await canvas.evaluate(element => {
    window.captured = []
    element.addEventListener('gotpointercapture', e => window.captured.push(e.pointerId))
  })
  await page.mouse.move(x,y)
  await page.mouse.down()
  await page.mouse.move(x+14,y,{steps:4})
  await page.mouse.move(x+20,y)
  const captured = await page.evaluate(() => window.captured)
  assert.equal(captured.length,1)
  const release = await page.evaluate(async t => {
    const scroll = document.querySelector('#stage').firstElementChild.shadowRoot.querySelector('.scroll')
    scroll.scrollTop = t.box.y+t.box.height/2 - (scroll.clientHeight+32)
    await window.probe.settle()
    const {box} = window.probe.measure().boxes.find(item => item.thing.kind==='keeper' && item.thing.id===t.thing.id)
    return {x:box.x+box.width/2,y:box.y+box.height/2,scroll:scroll.scrollTop}
  }, last)
  assert.ok(release.y >= stage[1] && release.y < 640)
  await page.mouse.move(release.x,release.y,{steps:5})
  await page.mouse.up()
  const after = await page.evaluate(() => window.probe.measure())
  record({label:id+'-outside',release,hidden:last.thing,stage,captured,moves:after.moves,opened:after.opening})
  assert.deepEqual(after.moves,[])
  assert.deepEqual(after.opening,[])
  const shown = await page.evaluate(t => window.probe.reveal(t),last.thing)
  await page.mouse.click(shown.x+shown.width/2,shown.y+shown.height/2)
  assert.deepEqual(await page.evaluate(() => window.probe.measure().opening), [last.thing])
}

async function reportIdentity(page, engine) {
  const width = 1040, height = 600
  await page.setViewportSize({ width, height })
  await page.evaluate(() => window.probe.show('btop', 4, 1))
  const sender = page.locator('#stage .flow .nm span').first()
  for (const same of [true, false, true]) {
    const label = same ? 'sender가 보낸 소식…' : '읽을 소식…'
    const target = await page.evaluate(text => window.probe.rename(text), label)
    const text = await sender.textContent()
    const box = await sender.boundingBox()
    record({label: 'sender-' + engine, target, text, box})
    assert.equal(text, 'sender')
    assert.ok(box && box.width > 0 && box.height > 0)
  }
  await page.evaluate(() => window.probe.show('machine', 4, 1))
  for (const count of [null, 12, 0, null]) {
    await page.evaluate(n => window.probe.rename('소식…', n), count)
    const shown = await page.locator('#stage .mod .number').first().evaluate(el => ({
      text: el.textContent, unknown: el.classList.contains('unknown'), width: el.getBoundingClientRect().width,
    }))
    record({label:'count-' + engine, count, ...shown})
    assert.equal(shown.unknown, count === null)
    assert.equal(shown.text, count === null ? '모름' : String(count))
    assert.ok(shown.width > 0)
  }
  for (const id of ['cult', 'glass', 'ink']) {
    await page.evaluate(id => window.probe.show(id, 16, 5), id)
    const caption = page.locator(id === 'cult' ? '#stage .say' : '#stage .words').first()
    const sequence = []
    for (const title of ['오늘의 소식…', '모두가전해준소식'.repeat(6), '오늘의 소식…']) {
      const target = await page.evaluate(title => window.probe.rename(title), title)
      const observed = await caption.evaluate(el => {
        const {x,y,width,height,right,bottom} = el.getBoundingClientRect()
        return { visible: !el.hidden, text: el.hidden ? null : el.textContent, x,y,width,height,right,bottom,
          excess: el.scrollWidth - el.clientWidth }
      })
      sequence.push(observed)
      record({label:'caption-' + engine + '-' + id, title, target, ...observed})
      if (engine === 'chromium' && observed.visible) await page.screenshot({ path:join(out,engine+'-caption-'+id+'.png') })
      assert.ok(target.box && target.errors.length === 0, id + ' has no focus target')
    }
    try {
      assert.equal(sequence[0].visible, false, id + ' repeated a complete flow title')
      assert.equal(sequence[2].visible, false, id + ' left a stale caption')
      assert.equal(sequence[1].visible, true, id + ' omitted a clipped title')
      assert.ok(sequence[1].text.includes('모두가전해준소식'.repeat(6)))
      const {x,y,right,bottom,excess} = sequence[1]
      assert.ok(x >= 0 && y >= 0 && right <= width && bottom <= height && excess <= 1, id + ' caption outside')
    } catch (error) { report.failures.push(engine + ' ' + id + ' title: ' + error.message) }
  }
}

async function liveQuestion(page, engine) {
  for (const [width, height] of [[1304, 730], [1040, 504]]) {
    await page.setViewportSize({width, height})
    await page.evaluate(() => window.probe.show('btop', 4, 2))
    const ask = page.locator('#stage .ask').first()
    const first = await ask.elementHandle()
    for (const [step, partial] of [[0, false], [1, true], [2, false]]) {
      await page.evaluate(partial => window.probe.refreshAsk(partial), partial)
      const state = await first.evaluate(element => {
        const root = element.getRootNode()
        const box = e => {
          const {x,y,width,height,right,bottom} = e.getBoundingClientRect()
          return {x,y,width,height,right,bottom}
        }
        const day = root.querySelector('.day'), next = root.querySelectorAll('.ask')[1]
        const meta = Array.from(element.querySelectorAll('.do > span'), box)
        return { present: element.isConnected, card: box(element), next: box(next),
          permission:element.querySelector('.pill').textContent, count:element.querySelector('.questions').textContent,
          age:element.querySelector('.age').textContent, total:day.querySelector('b').textContent,
          slots:window.probe.slots, start:box(day), edge:Math.max(...meta.map(r => r.right)), meta }
      })
      record({ label: 'terminal-' + engine + '-' + width + '-' + step, ...state })
      assert.ok(state.present)
      assert.equal(state.permission, partial ? '읽기' : '답하기')
      assert.equal(state.count, partial ? '' : '질문 2개')
      assert.equal(state.age, partial ? '' : '2분째')
      assert.equal(state.total, partial ? '3+' : '5')
      assert.ok(state.edge <= state.next.x, 'question overlaps the next one')
      if (engine === 'chromium') await page.screenshot({path:join(out,'terminal-' + width + '-' + step + '.png')})
      await page.mouse.move(state.start.x + (width - 2 * state.start.x) / (2 * state.slots), state.start.y + 3)
      await page.evaluate(() => window.probe.settle())
      const halfHour = await page.locator('#stage .then-time b').textContent()
      assert.equal(halfHour, state.total)
      record({label:'terminal-time-' + engine + '-' + width + '-' + step, halfHour})
      await page.mouse.move(0, 0)
    }
    const box = await ask.boundingBox()
    await page.mouse.click(box.x + box.width / 2, box.y + box.height / 2)
    const shot = await page.evaluate(() => window.probe.measure())
    assert.deepEqual(shot.opening, [{kind:'ask',id:'ask-0'}])
    assert.deepEqual(shot.moves, [])
  }
}

async function checkAmbient(page, id, engine) {
  await page.setViewportSize({ width: 1304, height: 730 })
  await page.evaluate(async id => {
    window.measured = []
    const draw = CanvasRenderingContext2D.prototype.fillText
    CanvasRenderingContext2D.prototype.fillText = function(word, x, y, limit) {
      if (this.canvas.closest('.page')) {
        const bounds = this.measureText(word)
        const span = Math.min(limit, bounds.width)
        const left = this.textAlign === 'center' ? x - span / 2 : this.textAlign === 'right' ? x - span : x
        window.measured.push({left, right: left+span, top:y - bounds.actualBoundingBoxAscent,
          bottom:y + bounds.actualBoundingBoxDescent, word})
      }
      return draw.apply(this, arguments)
    }
    await window.probe.show(id, 4, 2, false, false, false, false)
  }, id)
  const before = await page.evaluate(() => window.probe.measure())
  const person = before.boxes.find(b => b.thing.kind === 'keeper')
  const ticks = await page.evaluate(() => window.probe.advanceClock())
  const { x, y, width: w, height: h } = person.box
  await page.evaluate(() => { window.measured = [] })
  await page.mouse.move(x+w/2,y+h/2)
  await page.evaluate(() => window.probe.settle())
  const after = await page.evaluate(() => window.probe.measure())
  const lines = await page.evaluate(() => Array.from(new Map(window.measured.map(m => [JSON.stringify(m), m])).values()))
  const overlaps = lines.flatMap((a,i) => lines.slice(i+1).filter(b => a.left < b.right && a.right > b.left &&
    a.top < b.bottom && a.bottom > b.top).map(b => [a.word,b.word]))
  const outside = lines.filter(a => a.left < 0 || a.right > 1304 || a.top < 0 || a.bottom > 730)
  // Playwright's WebKit screenshot injects an inline style. Read this
  // single canvas directly, keeping the same CSP and violation assertions.
  const focusPath = join(out, id + '-' + engine + '-focus.png')
  if (engine === 'webkit') {
    const png = await page.locator('#stage .scroll canvas').evaluate(c => c.toDataURL('image/png').split(',')[1])
    await writeFile(focusPath, Buffer.from(png, 'base64'))
  } else await page.screenshot({ path: focusPath })
  await page.mouse.click(x+w/2,y+h/2)
  const clicked = await page.evaluate(() => window.probe.measure())
  const item = { label: id + '-' + engine + '-quiet', focus: after.pointed, initial: person.box, requests: after.requests, ticks,
    opened: clicked.opening, lines: lines.length, overlaps, outside, overflow: after.overflow, moves: clicked.moves }
  record(item)
  assert.equal(ticks,0)
  assert.ok(lines.length > 0)
  assert.deepEqual(overlaps, [])
  assert.deepEqual(outside, [])
  assert.deepEqual(after.boxes, before.boxes)
  assert.deepEqual(after.pointed, person.thing)
  assert.deepEqual(clicked.opening, [person.thing])
  assert.deepEqual(clicked.moves, [])
  assert.ok(after.requests.length && after.requests.every(active => !active))
  assert.equal(after.overflow, 0)
  for (const [on, unread, value] of [[false, true, '—'], [true, true, '1+'], [true, false, '1'], [false, false, '0']]) {
    const observation = await page.evaluate(async ([on, unread]) => {
      window.measured = []
      const before = window.probe.measure().frameTimes.length
      await window.probe.observation(on, unread)
      const after = window.probe.measure()
      return { labels: window.measured, draws: after.frameTimes.length - before, boxes: after.boxes, moves: after.moves }
    }, [on,unread])
    record({label:id + '-' + engine + '-turns', on, unread, draws:observation.draws, labels:observation.labels})
    assert.equal(observation.draws,1)
    assert.deepEqual(observation.boxes, before.boxes)
    assert.deepEqual(observation.moves, [])
    assert.ok(observation.labels.some(m => m.word === '실행 ' + value + ' / 4명'))
  }
}

const chrome = await chromium.launch({ args: ['--enable-unsafe-swiftshader'] })
async function run(engine, url, tab) {
  const browser = engine === chromium ? chrome : await engine.launch()
  try {
    const ids = await isolated(browser, url, page => page.evaluate(() => window.probe.ids))
    try { await isolated(browser,url,page=>checkLodge(page,engine.name())) }
    catch (error) { report.failures.push(engine.name()+' Lodge priority: '+error.message); console.error(error) }
    try { await isolated(browser, new URL('?transfer&ambient&gap', tab), page => checkObservedTime(page,engine.name())) }
    catch (error) { report.failures.push(engine.name() + ' held turn: ' + error.message); console.error(error) }
    try { await isolated(browser, new URL('?transfer&ambient', tab), page => chooseDirectly(page,engine.name())) }
    catch (error) { report.failures.push(engine.name() + ' direct: ' + error.message); console.error(error) }
    for (const id of ['quiet', 'dusk']) {
      try { await isolated(browser, url, page => checkAmbient(page, id, engine.name())) }
      catch (error) { report.failures.push(engine.name() + ' ' + id + ': ' + error.message); console.error(error) }
    }
    await isolated(browser, tab, async page => {
      for (const [width, height] of [[1670, 950], [980, 800], [390, 844], [844, 390], [1670, 950]]) {
        await page.setViewportSize({ width, height })
        await page.evaluate(() => new Promise(done => requestAnimationFrame(() => requestAnimationFrame(() => done()))))
        const { viewport, screen, short, mobile } = await page.evaluate(() => window.tabProbe.measure())
        const reading = { browser: engine.name(), window: [width, height], screen, short, mobile, viewport }
        record(reading)
        try {
          assert.deepEqual(viewport, [width, height])
          if (Math.min(...screen) > 0) assert.equal(short, Math.min(...screen))
          if (width === 1670 || width === 390) assert.equal(mobile, width === 390)
        } catch (error) { report.failures.push({ ...reading, reason: error.message }) }
      }
    })
    for (const choice of ['sender','actor']) {
      try { await isolated(browser, new URL('?transfer&choice='+choice,tab), p=>distinguishChoices(p,engine.name(),choice)) }
      catch (error) { report.failures.push(engine.name()+' '+choice+' choice: '+error.message); console.error(error) }
    }
    try { await isolated(browser, new URL('?transfer&bars', tab), page => checkCards(page, engine.name())) }
    catch (error) { report.failures.push(engine.name() + ' csp: ' + error.message); console.error(error) }
    try { await isolated(browser, url, page => reportIdentity(page, engine.name())) }
    catch (error) { report.failures.push(engine.name() + ' identity: ' + error.message); console.error(error) }
    try { await isolated(browser, url, page => liveQuestion(page, engine.name())) }
    catch (error) { report.failures.push(engine.name() + ' question: ' + error.message); console.error(error) }
    if (engine !== chromium) {
      try {
        await checkFlowFrames(browser, new URL('../', url))
        record({label: engine.name() + '-first-frame', visibleAtMount: false, clickedAfterResize: true})
      } catch (error) { report.failures.push(engine.name() + ' frames: ' + error.message); console.error(error) }
      if (report.failures.length === 0) {
        const names = await isolated(browser, url, page => page.evaluate(() => window.probe.entries))
        await saveGallery(browser, out, report, names)
      }
      return
    }
    const heading = '.lk-card[data-kind="flow"] .lk-head'
    const solid = heading + ' { background-color: oklch(var(--glass)) !important }'
    for (const [name, css, context] of [
      ['trace', ''],
      ['solid', solid],
      ['narrow', solid + heading + ' { margin-inline: 38px !important }'],
      ['down', solid + heading + ' { transform:translateY(36px) !important }'],
      ['no-heading', heading + ' { visibility: hidden !important }'],
      ['no-fill', heading + ' { background: transparent !important }'],
      ['clear-card', '.lk-card { background:transparent !important; border-color:transparent !important }'],
      ['no-shade', '.lk-card { box-shadow:none !important }'],
      ['color-image', heading + ' { background: linear-gradient(168deg, color-mix(in srgb, var(--pane) 80%, white),var(--pane) 40%,color-mix(in srgb, var(--pane) 72%, black)) !important }'],
      ['shorter', heading + ' { min-height:56px !important }'],
    ]) {
      try { await isolated(browser, new URL('?transfer&bars', tab), page => checkCards(page, engine.name(), {name, css, context})) }
      catch (error) { report.failures.push('below ' + name + ': ' + error.message); console.error(error) }
    }
    try {
      await checkFlowFrames(browser, new URL('../', url))
      record({label: 'first-frame', visibleAtMount: false, clickedAfterResize: true})
    } catch (error) { report.failures.push('initial frames: ' + error.message); console.error(error) }
    try { await isolated(browser, tab, checkList) }
    catch (error) { report.failures.push('tab: ' + error.message); console.error(error) }
    try { await isolated(browser, tab, page => keyboard(page, ids)) }
    catch (error) { report.failures.push('keyboard: ' + error.message); console.error(error) }
    try { await isolated(browser, new URL('?transfer', tab), changeReceiver) }
    catch (error) { report.failures.push('receiver: ' + error.message); console.error(error) }
    try { await isolated(browser, url, groupAddress) }
    catch (error) { report.failures.push('one-member: ' + error.message); console.error(error) }
    for (const id of ids) await isolated(browser, url, async page => {
      try { await viewOnly(page, id) }
      catch (error) { report.failures.push(id + '-viewer: ' + error.message); console.error(error) }
      for (const size of [[1600, 900, 59, 17], [1040, 504, 140, 45], [1304, 730, 4, 2], [1304, 730, 0, 0]]) {
        try { await exercise(page, id, ...size) }
        catch (error) { report.failures.push(id + ': ' + error.message); console.error(error) }
      }
      if (await page.locator('#stage .scroll canvas').count()) {
        try { await capturedRelease(page,id) }
        catch (error) { report.failures.push(id + ' capture: ' + error.message); console.error(error) }
      }
    })
  } finally { await browser.close() }
}

const isolatedRoot = await mkdtemp(resolve('.flow-views-'))
let server
try {
  // The same Relay and virtual modules as the dashboard unit tests, with Vite's real fonts and CSS.
  await build({ configFile: resolve('vitest.config.ts'), plugins: [tailwind()], build: {
    outDir: dist, minify: false, rollupOptions: { input: resolve('e2e/lanes-tab.html') },
    assetsInlineLimit: 0, target: 'es2022',
  } })
  // This second app receives no workspace, route, shell, auth, API, generated document or settings file.
  await cp('src/flow-views', join(isolatedRoot, 'src/flow-views'), { recursive: true })
  await cp('src/assets/fonts', join(isolatedRoot, 'src/assets/fonts'), { recursive: true })
  await cp('src/assets/illustrations', join(isolatedRoot,'src/assets/illustrations'), {recursive:true})
  for (const name of ['keeper-portrait', 'keeper-activity', 'flow-view-ids', 'type-guards']) {
    await cp('src/lib/' + name + '.ts', join(isolatedRoot, 'src/lib/' + name + '.ts'))
  }
  for (const name of ['lanes-stage.ts', 'lanes-stage.html', 'flow-frames.html']) await cp('e2e/' + name, join(isolatedRoot, 'e2e', name))
  await writeFile(join(isolatedRoot, 'tsconfig.json'), JSON.stringify({
    extends: '../tsconfig.json', include: ['src'], compilerOptions: { types: ['vite/client', 'node'] },
  }))
  try {
    execFileSync(resolve('node_modules/.bin/tsc'), ['--noEmit', '-p', isolatedRoot], { stdio: 'inherit' })
    report.standaloneTypes = true
  } catch { report.failures.push('Type check of isolated drawings failed') }
  await build({ root: isolatedRoot, configFile: false, base: '/viewer/', build: {
    outDir: join(dist, 'viewer'), minify: false, rollupOptions: { input: ['lanes-stage.html', 'flow-frames.html'].map(f => join(isolatedRoot, 'e2e', f)) },
    assetsInlineLimit: 0, target: 'es2022',
  } })
  server = await preview({ configFile: false, build: { outDir: dist }, preview: { host: '127.0.0.1', port: 0, headers: { 'Content-Security-Policy': policy } } })
  const tab = new URL('e2e/lanes-tab.html', server.resolvedUrls.local[0])
  const url = new URL('viewer/e2e/lanes-stage.html', server.resolvedUrls.local[0])
  for (const engine of [chromium, webkit]) await run(engine, url, tab)
  assert.deepEqual(report.failures, [])
} finally {
  if (chrome.isConnected()) await chrome.close()
  await writeFile(join(out, 'report.json'), JSON.stringify(report, null, 2))
  await server?.close()
  await rm(isolatedRoot, { recursive: true, force: true })
  await rm(dist, { recursive: true, force: true })
}
