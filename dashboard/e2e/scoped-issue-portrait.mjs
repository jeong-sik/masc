import assert from 'node:assert/strict'
import { keeperPath } from '../src/routes/paths.ts'

// These are search results, so an issue number is only unique inside its repository.
const items = ['alpha', 'beta'].map((repo, index) => ({
  number: 12,
  ...(index===0?{user:{login:'sample-person',avatar_url:'https://avatars.githubusercontent.com/u/10?v=4'}}:{}),
  title: '프로젝트에서 같은 번호로 열린 이슈의 상태와 상세 링크 확인하기',
  state: index === 0 ? 'open' : 'closed',
  html_url: 'https://github.com/example/' + repo + '/issues/12',
})).concat(Array.from({length:9}, (_, index) => ({
  number: 80 + index,
  title: '일정 검토 ' + (index + 1),
  state: 'open',
  html_url: 'https://github.com/' + (index === 0 ? 'organization/another-repository-with-a-very-long-project-name' : 'example/alpha') + '/issues/' + (80 + index),
})))

export async function checkIssueTargets({ page, origin, mobile, label, capture }) {
  let avatarRequests = 0
  await page.route('https://avatars.githubusercontent.com/**', async route => {
    avatarRequests++
    console.log('Profile request',label,avatarRequests)
    assert.equal(route.request().resourceType(),'image')
    if (avatarRequests===1) return route.fulfill({status:404,body:'no photo'})
    await route.fulfill({contentType:'image/svg+xml',body:'<svg xmlns="http://www.w3.org/2000/svg" width="32" height="32"><circle cx="16" cy="16" r="15" fill="#4979b0"/></svg>'})
  })
  await page.route(url => url.origin === origin && url.pathname === '/api/v1/keepers/dawn/chat/history/page', route => {
    const now = Math.floor(Date.now() / 1000)
    const result = { items, total_count: items.length }
    return route.fulfill({ json: { has_more: false, next_cursor: null, messages: [
      { id: 'ask', role: 'user', ts: now - 15, speaker_authority: 'owner', content: '이슈를 찾아 주세요.' },
      { id: 'hits', role: 'tool', ts: now - 10, tool_call_name: 'github_search_issues',
        status: 'ok', tool_output: result, content: JSON.stringify(result) },
      { id: 'answer', role: 'assistant', ts: now - 5, content: '담당 이슈를 모았어요.' },
    ] } })
  })
  await page.evaluate(path => { location.hash = path }, keeperPath('dawn', 'chat'))
  const list = page.locator('.kp-chat-main .cr-scan-card')
  const first = list.getByRole('button', { name: /alpha.*프로젝트/ })
  const link = list.getByRole('link')
  await first.waitFor()
  const row = list.locator('.cr-scan-row').first()
  const portrait = row.getByRole('button', { name: 'sample-person 프로필 사진 불러오기' })
  const pill = row.getByRole('button', { name: 'open', exact: true })
  await portrait.waitFor()
  await pill.waitFor()
  await page.evaluate(() => document.fonts.ready)
  const nextFrame = () => page.evaluate(() => new Promise(done => requestAnimationFrame(() => requestAnimationFrame(() => done()))))
  const getFocus = async stage => {
    await nextFrame()
    const fact = await page.evaluate(() => {
      const el = document.activeElement
      const rect = el.getBoundingClientRect()
      const hit = document.elementFromPoint(rect.left + rect.width/2,rect.top + rect.height/2)
      return {
        name:el.getAttribute('aria-label') ?? el.textContent.slice(0,35),
        index: Array.from(document.querySelectorAll('.cr-scan-toggle')).indexOf(el),
        visible: !!hit && el.contains(hit),
        y:[Math.round(rect.top),Math.round(rect.bottom),innerHeight],
        hit: hit?.closest('button')?.className,
      }
    })
    console.log('Scan focus',label,stage,JSON.stringify(fact))
    return fact
  }
  const more = page.locator('.kp-chat-main .cr-scan-controls button').first()
  await more.scrollIntoViewIfNeeded()
  await more.focus()
  await more.press('Enter')
  await list.locator('.cr-scan-item').nth(10).waitFor()
  const next = await getFocus('open')
  await capture(page,label+'-expanded')
  const collapse = page.locator('.kp-chat-main .cr-scan-controls button').last()
  await collapse.scrollIntoViewIfNeeded()
  await collapse.focus()
  await collapse.press('Enter')
  await list.locator('.cr-scan-item').nth(8).waitFor({state:'detached'})
  const previous = await getFocus('collapse')
  await capture(page,label+'-collapsed')
  assert.equal(next.index,8)
  assert.ok(await more.evaluate(button => document.activeElement === button))
  await row.evaluate(row => row.scrollIntoView({block:'center',behavior:'instant'}))
  await nextFrame()
  const badges = await list.locator('.cr-scan-scope').evaluateAll(nodes => nodes.slice(0,3).map(el => {
    const text = el.querySelector('bdi').firstChild
    const range = new Range()
    const lines=new Range()
    lines.selectNodeContents(el.querySelector('bdi'))
    const start = text.textContent.lastIndexOf('/') + 1
    range.setStart(text,start)
    range.setEnd(text,start+1)
    const box=el.getBoundingClientRect()
    const char=range.getBoundingClientRect()
    return {
      repo:text.textContent,client:el.clientWidth,scroll:el.scrollWidth,
      endOfFirstDifferentLetter:Math.ceil(char.right-box.left),
      entireName: el.scrollWidth <= el.clientWidth && Array.from(lines.getClientRects()).every(line =>
        line.left >= box.left && line.right <= box.right && line.top >= box.top && line.bottom <= box.bottom),
      letterFits: char.right <= box.right,
    }
  }))
  console.log('Scan badges',label, JSON.stringify(badges))
  assert.deepEqual(badges.slice(0,2).map(b => b.repo),['example/alpha','example/beta'])
  const inspect = async phase => {
    const result = await row.evaluate((el, mobile) => {
      const rect = el.getBoundingClientRect()
      const buttons = Array.from(el.querySelectorAll('button'))
      const targets = buttons.map(button => {
        const box = button.getBoundingClientRect()
        const after = getComputedStyle(button, '::after')
        const width = Math.max(box.width,parseFloat(after.width)||0)
        const height = Math.max(box.height,parseFloat(after.height)||0)
        const cx = box.left + box.width/2
        const cy = box.top + box.height/2
        const missed = []
        for (let iy of [-1, 0, 1]) {
          for (let ix of [-1, 0, 1]) {
            if (ix && iy) continue
            const x = Math.round(cx+ix*(width/2-2)), y = Math.round(cy+iy*(height/2-2))
            const hit = document.elementFromPoint(x,y)?.closest('button')
            if (hit!==button) missed.push([x,y,hit?.className])
          }
        }
        return {name:button.className,w:Math.round(width),h:Math.round(height),
          small:mobile && (width<43.99 || height<43.99),missed}
      })
      return {viewport:innerWidth,theme:document.documentElement.dataset.theme, width:Math.round(rect.width),
        columns:getComputedStyle(el).gridTemplateColumns,
        overflow:Math.max(document.documentElement.scrollWidth-innerWidth,el.scrollWidth-el.clientWidth),
        targets}
    },mobile)
    console.log('Portrait targets',label,phase,JSON.stringify(result))
    assert.equal(result.targets.length, phase==='loaded'?2:3)
    assert.equal(result.overflow,0)
    assert(result.targets.every(t=>!t.small && t.missed.length===0))
  }
  await inspect('ask')
  assert.equal(avatarRequests,0)
  await capture(page,label+'-ask')
  if (mobile) await portrait.tap()
  else await portrait.click()
  const retry = row.getByRole('button', { name: 'sample-person 프로필 사진 다시 불러오기' })
  await retry.waitFor()
  assert.equal(avatarRequests,1)
  assert.equal(await first.getAttribute('aria-expanded'),'false')
  assert.equal(await page.locator('.cr-scan-filter').count(),0)
  await inspect('failed')
  if (mobile) await retry.tap()
  else await retry.click()
  const photo = row.locator('img.cr-avatar')
  await photo.waitFor()
  const size = await photo.evaluate(async img => {
    if (!img.complete) await new Promise((resolve,reject)=>{
      img.addEventListener('load',resolve,{once:true})
      img.addEventListener('error',()=>reject(new Error('Image request failed')),{once:true})
    })
    await img.decode()
    return [img.naturalWidth,img.naturalHeight]
  })
  assert.deepEqual(size,[32,32])
  assert.equal(avatarRequests,2)
  assert.equal(await first.getAttribute('aria-expanded'),'false')
  assert.equal(await page.locator('.cr-scan-filter').count(),0)
  await inspect('loaded')
  await capture(page,label+'-loaded')
  const hide = page.getByRole('button', {name:'사진 숨기기',exact:true})
  if (mobile) await hide.tap()
  else await hide.click()
  await portrait.waitFor()
  await row.evaluate(row => row.scrollIntoView({block:'center',behavior:'instant'}))
  await inspect('hidden')
  assert.equal(avatarRequests,2)
  assert.equal(await row.locator('img.cr-avatar').count(),0)
  assert.equal(await first.getAttribute('aria-expanded'),'false')
  if (mobile) {
    // Tap the first line of text just below the old filter position. A tap in
    // the middle of the disclosure button missed the filter's extended hit area.
    const title = first.locator('.cr-scan-title')
    await page.evaluate(() => document.fonts.ready)
    const { x, y } = await title.evaluate(el => {
      el.scrollIntoView({ block: 'center', behavior: 'instant' })
      const box = el.getBoundingClientRect()
      const text = document.createRange()
      text.selectNodeContents(el.querySelector('bdi'))
      const line = text.getClientRects()[0]
      return {
        x: Math.floor(Math.min(line.right, box.right)) - 2,
        y: Math.ceil(Math.max(line.top, box.top)) + 1,
      }
    })
    await page.touchscreen.tap(x, y)
  } else {
    await first.press('Enter')
  }
  assert.equal(await page.locator('.cr-scan-filter').count(), 0, 'Tapping the title must not filter the list')
  assert.equal(await link.getAttribute('href'), items[0].html_url)
  await capture(page, label+'-issue-target')
  const closed = list.getByRole('button', { name: 'closed', exact: true })
  if (mobile) await closed.tap()
  else await closed.click()
  await first.waitFor({ state: 'detached' })
  assert.equal(await link.count(), 0)
  const second = list.getByRole('button', { name: /beta.*프로젝트/ })
  if (mobile) await second.tap()
  else await second.press('Enter')
  assert.equal(await link.getAttribute('href'), items[1].html_url)
  assert.ok(badges.length===3 && badges.every(b=>b.entireName))
  assert.ok(next.visible && previous.visible)
  console.log('Portrait actions passed',label,avatarRequests)
}
