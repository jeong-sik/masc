import assert from 'node:assert/strict'
import { join } from 'node:path'
import { observeGesture } from './studio-gesture.mjs'

export async function trial(page, app, folder, mode, iteration) {
  const el = name => app.locator('[data-el="' + name + '"]')
  const old = el('score'), list = el('tracks'), toggle = el('toggleTracks'), grip = el('trackSize')
  const ready = el('recent').getByRole('button').first()
  await ready.waitFor()
  await page.evaluate(() => document.fonts.ready.then(() => undefined))
  const frames = (count = 4) => page.evaluate(async count => {
    while (count--) await new Promise(requestAnimationFrame)
  }, count)
  const obs = await app.evaluateHandle(root => {
    const out = { marks: {}, delays: [], long: [], animation: [] }
    root.addEventListener('click', event => { out.start = event.timeStamp }, { once: true, capture: true })
    function show(name, query) {
      if (out.start && !(name in out.marks) && root.querySelector(query))
        out.marks[name] = +(performance.now() - out.start).toFixed(1)
    }
    const state = new MutationObserver(() => {
      show('tracks', '.ms-track-row')
      show('svg', '[data-el=score] svg path')
      if (out.marks.tracks && !root.querySelector('[data-el=document][aria-busy=true]')) {
        out.marks.ready = +(performance.now() - out.start).toFixed(1)
        state.disconnect()
      }
    })
    state.observe(root, { childList: true, subtree: true, attributes: true, attributeFilter: ['aria-busy'] })
    const observers = []
    for (const type of ['longtask', 'long-animation-frame']) {
      if (!PerformanceObserver.supportedEntryTypes.includes(type)) continue
      const observer = new PerformanceObserver(list => {
        for (const entry of list.getEntries()) {
          if (entry.entryType === 'longtask') out.long.push(+entry.duration.toFixed(1))
          else out.animation.push([+entry.duration.toFixed(1), +entry.scripts.reduce((a,b) => a + b.forcedStyleAndLayoutDuration, 0).toFixed(1)])
        }
      })
      observer.observe({ type })
      observers.push(observer)
    }
    return () => { observers.forEach(o => o.disconnect()); state.disconnect(); return out }
  })
  const opening = await observeGesture(app)
  await ready.click()
  await old.locator('svg path').first().waitFor({ state: 'attached' })
  await page.waitForFunction(() => document.querySelector('.ms-track-row') && !document.querySelector('[data-el=document][aria-busy=true]'))
  await frames(5)
  const first = await opening()
  const details = await obs.evaluate(fn => fn())
  await obs.dispose()
  console.info('STUDIO_OPEN ' + JSON.stringify({ mode, iteration, ...details, gaps: first.gaps.map(x=> +x.toFixed(1)), paint: first.toPaint }))
  assert.ok(details.marks.ready > 0)
  assert.equal(await list.locator('.ms-track-row').count(),12)
  const resting = await page.evaluate(async () => {
    const values = []
    let prev = await new Promise(requestAnimationFrame)
    for (let i = 0; i < 24; ++i) {
      const next = await new Promise(requestAnimationFrame)
      values.push(+(next - prev).toFixed(1)); prev = next
    }
    return values
  })
  await list.evaluate(e => { e.scrollTop = e.scrollHeight })
  await frames(3)
  const height = () => old.evaluate(e => e.clientHeight)
  const y = () => list.evaluate(e => e.scrollTop)
  const before = await height()
  const offset = await y()
  assert.ok(offset > 0)
  const clicks = []
  for (let i = 0; i < 48; ++i) {
    const opening = Boolean(i % 2)
    const stop = await observeGesture(app)
    await toggle.click()
    await frames()
    const { dispatch, span, gaps, toPaint } = await stop()
    const elapsed = ['pointerdown', 'pointerup', 'click'].flatMap(k => dispatch[k]??[]).reduce((a, b) => a + b, 0)
    assert.equal(await toggle.getAttribute('aria-expanded'), String(opening))
    assert.equal(await list.isVisible(), opening)
    assert.equal(await grip.isVisible(), opening)
    if (opening) {
      assert.equal(await y(), offset)
      assert.equal(await height(), before)
      assert.equal(Number(await grip.getAttribute('aria-valuenow')), await list.evaluate(e => e.clientHeight))
    } else assert.ok(await height() > before)
    clicks.push({opening,span:span==null?null:+span.toFixed(1),dispatch:+elapsed.toFixed(1),maxGap:+Math.max(...gaps,0).toFixed(1),paint:toPaint?.click??null})
  }
  console.info('STUDIO_TOGGLE ' + JSON.stringify({ mode, iteration, offset, before, resting, clicks }))
  const canvas = list.locator('.ms-track-lane canvas').last()
  const pixels = await canvas.evaluate(c => {
    const {width,height}=c
    return {width,height,painted:c.getContext('2d').getImageData(0,0,width,height).data.some(x=>x!==0)}
  })
  assert.ok(pixels.painted)
  const above = await list.evaluate(e=>e.clientHeight)
  await grip.press('ArrowDown')
  await frames(3)
  assert.ok((await list.evaluate(e=>e.clientHeight)) < above)
  await grip.press('Enter')
  await frames(3)
  assert.equal(await list.evaluate(e=>e.clientHeight), above)
  await app.screenshot({path:join(folder, 'timing-'+mode+'-'+iteration+'.png')})
}
