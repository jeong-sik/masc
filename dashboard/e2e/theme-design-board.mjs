import { sweep } from './measure-sweep.mjs'
import assert from 'node:assert/strict'
import { buffer } from 'node:stream/consumers'
import { designBoardPath, designDraftLink, designStoryLink, keeperPath } from '../src/routes/paths.ts'
import { aDraft, designStudio, sha256 } from '../src/test-support/design-worker.ts'
import { graphqlOperation } from '../src/test-support/graphql-request.ts'
import { chatFrame, chatResponse, runStarted } from '../src/test-support/keeper-run-frames.ts'
import { inspectAt, placeAt } from '../../tools/design/src/serve/place.ts'
import { tar } from '../../tools/design/src/carry/tar.ts'
import { readDesignArea } from './theme-design-near.mjs'
import { focusTransfers, observeGesture } from './studio-gesture.mjs'

// As long as a note of three directions gets.
const NOTE = '세 방향을 두고 첫째를 그렸습니다. 첫째는 시각표입니다. 시작하는 시각을 맨 위에 가장 크게 두고, 대진과 장소를 그 아래 한 줄씩 놓습니다. '
  + '모습은 체육관 벽에 붙는 경기 시간표에서 왔습니다. 둘째는 대진표입니다. 두 모임의 이름을 양쪽에 크게 세우고, 시각은 그 사이에 작은 글로 적습니다. '
  + '모습은 결승전 포스터에서 왔습니다. 셋째는 약도입니다. 체육관으로 오는 길을 먼저 그리고, 시각과 대진은 길이 끝나는 곳에 적습니다. '
  + '모습은 동네 가게 문에 붙은 찾아오는 길에서 왔습니다. 처음 오는 사람이 가장 먼저 찾는 것이 시각이라서 첫째부터 그렸습니다. '
  + '중계할 주소는 아직 정해지지 않아서 방송의 이름만 적었습니다. 경기장 사진은 받지 못해 넣지 않았습니다. 받으면 시각 옆의 빈 자리에 놓겠습니다. '
  + '점수를 적을 자리는 경기가 끝난 뒤에 장소와 바꿉니다. 둘째와 셋째는 아직 그리지 않았습니다. '
  + '이 시안이 마음에 걸리면 그 가운데 하나에서 다시 시작하겠습니다.'

// Produce real PNG files locally in the same browser. No project data leaves the fixture.
async function card(page, colour, title) {
  await page.setContent(`<html lang="ko"><style>
    * { box-sizing:border-box } body { margin:0; font:16px/1.5 sans-serif }
    article { width:1440px; height:1589px; padding:24px; color:white; background:${colour} }
    h1 { margin:28px 0 0; font-size:34px } p { margin:8px 0 }
    footer { border-top:1px solid #ffffff60; margin-top:28px; padding-top:16px }
  </style><article>동네 리그 · 예시<h1>${title}</h1>
    <p>새벽 vs 노을</p><footer>장소　우리 체육관<br>중계　동네 방송</footer></article></html>`)
  const box = page.locator('article')
  const bytes = await box.screenshot()
  const { width, height } = await box.boundingBox()
  const picture = await sha256(bytes)
  // Measure the same heading that is in the PNG. Only this fixture knows the
  // sample markup. The application receives the public projection of a point.
  const heading = await box.locator('h1').evaluate(element => {
    const style = getComputedStyle(element)
    const { x, y, width, height } = element.getBoundingClientRect()
    return {
      mark: 'e2', within: 'e1', tag: 'h1', words: element.textContent, reads: element.textContent,
      x, y, w: width, h: height, size: parseFloat(style.fontSize), weight: Number(style.fontWeight),
      family: style.fontFamily, ink: '#ffffff',
    }
  })
  const facts = {
    nodes: [{ mark: 'e1', tag: 'article', words: '', x: 0, y: 0, w: width, h: height, fill: colour }, heading],
    built: { places: {} }, worn: { looks: {} },
  }
  return { bytes, shot: { width, height, picture, glance: picture, frame: String(width) }, facts, heading }
}

async function dragProposal(page, size, grip, shift) {
  await grip.click({ trial: true })
  const box = await grip.boundingBox()
  const x = Math.round(box.x + box.width / 2), y = Math.round(box.y + box.height / 2)
  if (size === 'phone' && page.context().browser().browserType().name() === 'chromium') {
    const finger = await page.context().newCDPSession(page)
    const touch = (type, ...touchPoints) => finger.send('Input.dispatchTouchEvent', { type, touchPoints })
    try {
      await touch('touchStart', { x, y })
      await touch('touchMove', { x: x + shift.x, y: y + shift.y })
      await touch('touchEnd')
    } finally {
      await finger.detach()
    }
  } else {
    await page.mouse.move(x, y)
    const finish = size === 'desktop' && await observeGesture(grip)
    try {
      await page.mouse.down()
      await page.mouse.move(x + shift.x, y + shift.y, { steps: finish ? 24 : 4 })
      if (finish) {
        const preview = await page.waitForFunction(({ x, y }) => {
          const box = document.querySelector('.db-move-box')?.getBoundingClientRect()
          const at = document.querySelector('.db-selection-box')?.getBoundingClientRect()
          return box && at && Math.abs(box.x - at.x - x) < 1 && Math.abs(box.y - at.y - y) < 1
        }, shift, { timeout: 5000 })
        await preview.dispose()
      }
    } finally {
      await page.mouse.up()
      if (finish) console.info('DESIGN_ARRANGE', JSON.stringify(await finish()))
    }
  }
}

async function checkPublishedFiles({ page, size, capture, studio, files, kept }) {
  const component = 'components/Schedule.tsx'
  const sources = new Map([
    [component, `import './Schedule.css'

export function Schedule() {
  return (
    <article className="game">
      <h1>오후 2시</h1>
      <p>새벽 vs 노을</p>
    </article>
  )
}
`],
    ['components/Schedule.css', '.game { background: var(--night); color: white; }'],
    ['tokens.json', JSON.stringify({ night: { $type: 'color', $value: { colorSpace: 'srgb', components: [0.08, 0.16, 0.26] } } })],
  ])
  const parts = Array.from(sources, ([path, value]) => ({ name: kept.design + '/' + path, data: Buffer.from(value) }))
  const bytes = tar(parts), sha = await sha256(bytes)
  const entries = await Promise.all(parts.map(async ({ name, data }) => ({
    path: name.slice(kept.design.length + 1), from: bytes.indexOf(data), bytes: data.length, sha: await sha256(data), text: true,
  })))
  entries.sort((a, b) => a.from - b.from)
  files.set(sha, { type: 'application/x-tar', bytes, entries })
  kept.releases = [{ version: '1.0.0', draft: 1, kind: 'first', at: kept.drafts[0].at + 1, who: kept.owner, chosen: null, tar: sha, bytes: bytes.length }]
  await page.reload()
  const open = page.getByRole('button', { name: '파일 보기', exact: true })
  await open.scrollIntoViewIfNeeded()
  await capture(page, size + '-design-published')
  assert(!studio.calls.some(action => action.kind === 'release_files'))
  await open.click()
  const dialog = page.getByRole('dialog', { name: '1.0.0 파일' })
  const select = dialog.getByRole('combobox', { name: '파일 선택' })
  await select.waitFor()
  assert(!studio.calls.some(action => action.sha === sha))
  for (const [path, source] of sources) {
    await select.selectOption(path)
    const save = dialog.getByRole('link', { name: '이 파일 받기' })
    await save.waitFor()
    assert.equal(await dialog.locator('pre').textContent(), source)
    assert(await dialog.evaluate(panel => panel.scrollWidth <= panel.clientWidth + 1))
    if (path === component) await capture(page, size + '-design-release-files')
    const downloaded = page.waitForEvent('download')
    await save.click()
    const file = await downloaded
    assert.equal(file.suggestedFilename(), path.split('/').at(-1))
    assert.deepEqual(await buffer(await file.createReadStream()), Buffer.from(source))
  }
  await page.keyboard.press('Escape')
  await dialog.waitFor({ state: 'hidden' })
  assert.equal(studio.calls.filter(action => action.sha === sha).reduce((sum, action) => sum + action.most, 0),
    parts.reduce((sum, part) => sum + part.data.length, 0))
  const bundled = page.waitForEvent('download')
  await page.getByRole('button', { name: '전체 내려받기', exact: true }).click()
  const archive = await bundled
  assert.equal(archive.suggestedFilename(), kept.design + '-1.0.0.tar')
  assert.deepEqual(await buffer(await archive.createReadStream()), bytes)
  await page.getByRole('link', { name: '시안 1 비교', exact: true }).click()
  await page.locator('figure[data-draft="1"] img.db-page[src]').first().evaluate(image => image.decode())
  console.info(size, 'release files opened and downloaded with identical React, CSS and token bytes')
  console.info(size, 'release files, full archive and draft comparison were all reachable')
}

async function scrollHistory({ page, board, installation, designs, cards, capture }) {
  // Keep the assets identical across revisions to isolate the cost of
  // scrolling the board from the cost of downloading and decoding images.
  const design = 'season', count = 160
  const drafts = Array.from({ length: count }, (_, i) => {
    const n = count - i
    return aDraft(n, [cards[i % cards.length].shot], { from: n === 1 ? null : 1 })
  })
  const pins = drafts.map(({ n, shots: [shot] }) => ({
    id: n, draft: n, frame: shot.frame, picture: shot.picture, x: 12, y: 40, say: String(n), at: 1798000000,
  }))
  designs.push({ design, owner: 'dawn', brief: design, frames: [pins[0].frame], drafts, pins, rounds: [] })
  try {
    await page.goto(new URL('/dashboard/#' + designStoryLink(installation, design), page.url()).href)
    const table = board.locator('.db-table')
    await table.locator('.db-drawn .db-leaf img').first().waitFor()
    const scroll = async (table, step) => {
      const height = table.clientHeight, end = table.scrollHeight - height
      if (!height || end <= 0) throw new Error('Expected a scrollable design history')
      const stride = step || height
      const last = step ? 24 : Math.ceil(end / height)
      const gaps = []
      if (step) {
        table.scrollTop = 0
        await new Promise(requestAnimationFrame)
      }
      let previous = await new Promise(requestAnimationFrame)
      for (let i = step ? 1 : 0; i <= last; i++) {
        table.scrollTop = i * stride
        const now = await new Promise(requestAnimationFrame)
        gaps.push(now - previous)
        previous = now
      }
      return gaps
    }
    const gaps = await table.evaluate(scroll, 0)
    console.info('DESIGN_HISTORY', JSON.stringify({ count, gaps }))
    const oldest = table.locator('.db-drawn').last()
    assert(await oldest.evaluate(node => {
      const { top, bottom } = node.getBoundingClientRect()
      return top < innerHeight && bottom > 0
    }), 'The oldest draft should be reachable')
    const sibling = table.locator('.db-drawn').nth(count - 2).locator('.db-branch-link').last()
    assert.equal(await sibling.getAttribute('href'), '#' + designDraftLink(installation, design, 2, { compare: count }))
    const pin = oldest.locator('.db-remark')
    assert.equal(await pin.getAttribute('href'), '#' + designDraftLink(installation, design, 1, { frame: pins[0].frame }))
    const step = 36
    const short = await table.evaluate(scroll, step)
    assert(Math.abs(await table.evaluate(root => root.scrollTop) - step * short.length) < 1)
    console.info('DESIGN_SCROLL', JSON.stringify({ step, gaps: short }))
    const focus = await table.locator('.db-drawn > a').evaluateAll(focusTransfers)
    assert(Math.abs(await table.evaluate(root => root.scrollTop) - step * short.length) < 1,
      'Inspecting focus without scrolling must leave the same drafts in view')
    console.info('DESIGN_FOCUS', JSON.stringify(focus))
    // Chromium includes links in the default tab order on this desktop.
    // Keep the mouse over the same picture when returning by keyboard.
    if (page.context().browser().browserType().name() === 'chromium') {
      await table.evaluate(root => { root.scrollTop = 0 })
      const link = table.locator('.db-drawn > a').first()
      await link.hover()
      assert(await link.evaluate(a => getComputedStyle(a.querySelector('.db-leaf')).outlineStyle !== 'none'))
      await link.focus()
      await page.keyboard.press('Tab')
      await page.keyboard.press('Shift+Tab')
      const focused = await link.evaluate(a => a.matches(':hover:focus-visible')
        && getComputedStyle(a).outlineStyle !== 'none'
        && getComputedStyle(a.querySelector('.db-leaf')).outlineStyle === 'none')
      assert(focused, 'Leave the keyboard focus ring unobstructed by the thumbnail hover outline')
    }
    await capture(page, 'desktop-design-history')
  } finally {
    designs.pop()
  }
}

// Hold the pointer still as the enlarged picture scrolls underneath.
// Calculate the pin's location from its visible box, including the offset
// of its handle, independently of the coordinates sent to the worker.
async function dragToEdge({ page, pin, shot, inspections }) {
  await pin.hover()
  const start = await pin.evaluate((button, { y, height }) => {
    const handle = button.getBoundingClientRect()
    const sheet = button.parentElement.getBoundingClientRect()
    const stage = button.closest('.db-stage')
    const size = sheet.height / height
    return {
      x: handle.left + handle.width / 2, bottom: stage.getBoundingClientRect().top + stage.clientHeight - 8,
      offset: handle.top - sheet.top - y * size, size, top: stage.scrollTop, height, started: performance.now(),
    }
  }, { y: inspections.at(-1).y, height: shot.height })
  assert(Math.abs(start.size - 2) < 0.01)
  const count = inspections.length
  let shown
  await page.mouse.down()
  try {
    await page.mouse.move(start.x, start.bottom)
    const end = await page.waitForFunction(({ top, offset, size, height, started }) => {
      const button = document.querySelector('.db-stage button[data-in-hand]')
      const sheet = button.parentElement.getBoundingClientRect()
      const scrolled = button.closest('.db-stage').scrollTop - top
      const y = Math.round((button.getBoundingClientRect().top - sheet.top - offset) / size)
      return scrolled > 0 && y === height - 1 && { y, scrolled, elapsed: performance.now() - started }
    }, start, { timeout: 10_000 })
    shown = await end.jsonValue()
    await end.dispose()
    assert.equal(inspections.length, count)
  } catch (error) {
    console.error('DESIGN_EDGE', start, await pin.evaluateAll(([button]) => button && ({
      top: button.closest('.db-stage').scrollTop,
      sheet: button.parentElement.getBoundingClientRect().toJSON(),
      handle: button.getBoundingClientRect().toJSON(),
    })))
    await page.mouse.up()
    throw error
  }
  await Promise.all([
    page.waitForResponse(response => response.url().endsWith('/api/v1/lane-addons/operator')
      && response.request().postDataJSON().arguments.action.kind === 'inspect'),
    page.mouse.up(),
  ])
  assert.equal(inspections.length, count + 1)
  assert.equal(inspections.at(-1).y, shown.y)
  console.info('DESIGN_EDGE', JSON.stringify({ ...shown, drop: inspections.at(-1).y }))
}

let samples
export async function checkDesignBoard({ page, origin, size, capture, cycle }) {
  const distinct=[false,true,true,false,true,false,false,true][cycle]
  const trace=false
  const installation = 'studio', design = 'neighbourhood', owner = 'dawn'
  if(!samples){
    samples=[]
    for(let i=0;i<26;i++){
      const colour=['#152942','#155445','#713d24'][i%3]
      samples.push(await card(page,colour,'경기일 '+(1+i)+'일'))
    }
  }
  const cards=distinct?samples:samples.slice(0,2)
  let index=0
  const files = new Map(cards.map(({ shot, bytes }) => [shot.picture, { type: 'image/png', bytes }]))
  const pinTarget = (shot, x, y) => {
    const { facts } = cards.find(card => card.shot.picture === shot.picture)
    const hit = placeAt(facts, x, y)
    return { mark: hit.mark, on: hit.say }
  }
  const kept = {
    design, owner, brief: '동네 리그 일정', rounds: [], frames: [cards[0].shot.frame],
    drafts: cards.map(({ shot }, index) => aDraft(index + 1, [shot], { who: owner, note: index === 0 ? NOTE : '' })).reverse(),
  }
  const designs = [2,3,6,11,2,2].map((n,i)=>({
    ...kept, design:'design-fixture-'+i, brief:i===3?kept.brief:'Other '+i,
    drafts:Array.from({length:n},(_,j)=>aDraft(n-j,[cards[distinct?index++:j%2].shot],{who:owner,note:j===0?NOTE:'',from:n-j===1?null:1}))
  }))
  const studio = designStudio({ installation, files, pinTarget, designs })
  const messages = [], inspections = []
  const goalId = 'weekend-league'
  // A draft already names its author. Only the roster can say whether a
  // message may be addressed to them. Exercise both response orders.
  const roster = Promise.withResolvers()
  if (size !== 'phone') roster.resolve()
  await page.route(url => url.origin === origin && url.pathname === '/graphql', route => {
    const request = route.request()
    const op = graphqlOperation(request.url(), { body: request.postData() })
    if (op === 'KeeperRosterRelayQuery') return roster.promise.then(() => route.fallback())
    if (op === 'LaneAddonsRelayQuery') return route.fulfill({ json: studio.addons() })
    if (op === 'PulseGoalsQuery') return route.fulfill({ json: { data: { goals: {
      __typename: 'GoalsSnapshot', pendingApprovalsTotal: 0, goals: [{
        id: btoa('Goal:' + goalId), goalId, title: '동네 리그 일정 공유', phase: { kind: 'EXECUTING', resumePhase: null },
        linkedKeeperNames: ['mist', owner], linkedTaskSummary: { total: 2, done: 0, awaitingVerification: 0 },
        pendingApprovalCount: 0, updatedAt: '2026-12-27T09:00:00Z',
      }],
    } } } })
    return route.fallback()
  })
  await page.route(url => url.origin === origin && url.pathname === '/api/v1/lane-addons/operator', async route => {
    const request = route.request()
    const { action } = request.postDataJSON().arguments
    if (action.kind === 'inspect') {
      inspections.push(action)
      const card = cards[action.draft - 1]
      assert.equal(action.picture, card.shot.picture)
      assert.equal(action.frame, card.shot.frame)
      const result = inspectAt(card.facts, action.x, action.y)
      assert.equal(result.path.at(-1)?.mark, placeAt(card.facts, action.x, action.y).mark)
      return route.fulfill({ json: { status: 'confirmed', result } })
    }
    const result = await studio.fetch(request.url(), { body: request.postData() })
    await route.fulfill({ status: result.status, json: await result.json() })
  })
  await page.route(url => url.origin === origin && url.pathname === '/api/v1/keepers/chat/stream', async route => {
    const body = route.request().postDataJSON()
    messages.push(body)
    const stream = chatResponse([chatFrame(runStarted({ operationId: body.request_id, state: 'Queued', queuedCount: 1 }))])
    await route.fulfill({ contentType: 'text/event-stream', body: Buffer.from(await stream.arrayBuffer()) })
  })

  await page.addInitScript(()=>{
    const metrics=globalThis.__cards={}
    const ready=new MutationObserver(()=>{
      if(!metrics.ready&&document.querySelector('.db-designs a.db-bundle'))metrics.ready=+performance.now().toFixed(1)
      if(metrics.chose&&document.querySelector('.db-story .db-drawn')){
        metrics.story=+(performance.now()-metrics.chose).toFixed(1)
        ready.disconnect()
      }
    })
    ready.observe(document,{subtree:true,childList:true})
    addEventListener('click',e=>{if(e.target.closest('.db-designs a.db-bundle'))metrics.chose=e.timeStamp},true)
  })
  await page.goto(origin + '/dashboard/#' + designBoardPath(installation))
  const choose = page.locator('.db-designs a.db-bundle').filter({hasText:'동네 리그 일정'}).first()
  const entry = page.locator('.db-story .db-drawn > a.db-leaves').first()
  const picture = page.locator('.db-pane img.db-page[src]').first()
  await choose.waitFor()
  assert.equal(await page.locator('.db-designs a.db-bundle').count(),6)
  await page.locator('.db-designs .db-leaf img').first().evaluate(i=>i.decode())
  await choose.click()
  await entry.locator('img').first().evaluate(i=>i.decode())
  assert.equal(await page.locator('.db-story .db-drawn').count(),11)
  const early=await page.evaluate(()=>({...globalThis.__cards, firstPreview:+(performance.now()-globalThis.__cards.chose).toFixed(1)}))
  await page.evaluate(trace=>{
    const calls=[]
    globalThis.__diagnostic = {calls,active:false}
    if(trace)for(const [proto,names] of [[HTMLElement.prototype,['offsetTop','offsetHeight','offsetWidth','focus']], [Element.prototype,['clientWidth','clientHeight','scrollIntoView','scrollTo','getBoundingClientRect']]]) for (const name of names) {
      const desc=Object.getOwnPropertyDescriptor(proto,name)
      if(!desc?.configurable)continue
      const key=desc.get?'get':'value',orig=desc[key]
      if(typeof orig!=='function')continue
      Object.defineProperty(proto,name,{...desc,[key]:function(...args){
        const diag=globalThis.__diagnostic
        if (!diag.active) return orig.apply(this,args)
        const start=performance.now()
        const result=orig.apply(this,args)
        const dt=performance.now()-start
        if(dt>=0.05) calls.push([name,this.classList?.[0]||this.tagName,+dt.toFixed(2)])
        return result
      }})
    }
    window.addEventListener('pointerdown',e=>{if(e.target.closest('.db-drawn a.db-leaves')){const d=globalThis.__diagnostic;d.calls.length=0;d.start=e.timeStamp;d.active=true}},true)
  },trace)
  for(let k=0;k<4;k++){
    await entry.waitFor()
    const stop=await observeGesture(entry)
    await entry.click()
    await picture.evaluate(i=>i.decode())
    const result=await page.evaluate(async()=>{
      const d=globalThis.__diagnostic
      const decoded=performance.now()-d.start
      for(let t=0;t<5;t++)await new Promise(requestAnimationFrame)
      d.active=false
      const stage=document.querySelector('.db-stage')
      const img=document.querySelector('img.db-page')
      return {decoded:+decoded.toFixed(1),calls:d.calls,focused:document.activeElement===stage, image:[img.naturalWidth,img.naturalHeight]}
    })
    const gesture=await stop()
    assert.deepEqual(result.image,[1440,1589])
    const cost=['pointerdown','pointerup','click'].flatMap(t=>gesture.dispatch[t]??[]).reduce((a,b)=>a+b,0)
    const paint=gesture.toPaint?.click??null
    console.info("DESIGN_CARD_OPEN "+JSON.stringify({cycle,distinct,iteration:k,size,dispatch:+cost.toFixed(1),paint,gap:+Math.max(...gesture.gaps,0).toFixed(1),...result}))
    await page.goBack()
  }
  await entry.waitFor()
  await sweep(page.locator('.db-table'),'stories-'+cycle)
  const calls=studio.calls.filter(a=>a.kind==='pictures').map(a=>a.of.length)
  console.info('DEPLOYED_BOARD '+JSON.stringify({cycle,distinct,early,calls,designs:designs.length,files:files.size}))
  assert.equal(files.size,distinct?26:2)
  assert(calls.length&&calls.every(x=>x>=1&&x<=8))
}
