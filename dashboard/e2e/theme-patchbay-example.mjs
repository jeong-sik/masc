import assert from 'node:assert/strict'
import { THEME_PRESETS, isPictureTheme } from '../src/lib/appearance-names.ts'
import { openOfflineExample } from './offline-example.mjs'

export async function checkPatchbayExample({ page, example, size, capture }) {
  if (size === 'phone') await page.setViewportSize({ width: 320, height: 720 })
  await page.addInitScript(() => {
    window.blockedResources = []
    document.addEventListener('securitypolicyviolation', e => window.blockedResources.push(e.effectiveDirective))
  })
  const unexpected = await openOfflineExample(page, example)
  const go = async name => {
    const link = page.getByRole('navigation').getByRole('link', { name, exact: true })
    await link.click()
    await link.and(page.locator('[aria-current=page]')).waitFor()
  }
  const activate = button => size === 'phone' ? button.tap() : button.click()
  const press = name => activate(page.getByRole('button', { name, exact: typeof name === 'string' }))
  const choose = (name, value) => page.getByRole('combobox', { name, exact: true }).selectOption(value)
  const shot = async suffix => {
    await page.evaluate(() => window.scrollTo(0, 0))
    if(size==='phone')await inspectOverflow(page,suffix)
    assert(await page.evaluate(() => document.documentElement.scrollWidth <= innerWidth + 1), 'Horizontal overflow in ' + suffix)
    await capture(page, size + '-patchbay-example-' + suffix)
  }
  const outcome = value => page.locator('p[role="status"][data-outcome="' + value + '"]:visible').waitFor()
  const outside = page.getByRole('checkbox', { name: '다른 대화에 게시' })
  await outside.waitFor()
  await shot('rack')
  await outside.uncheck()
  await press('신호 시험')
  await outcome('matched')
  await press(/승인 규칙 보기/)
  assert.equal(await outside.isChecked(), false, 'Inspecting a node lost the draft')
  await press('예시 저장')
  await press('신호 시험')
  await outcome('unmatched')
  await choose('시험 신호', 'answers_here')
  await press('신호 시험')
  await outcome('matched')

  await go('한 가닥 잇기')
  const wire = page.locator('[data-pb-wire]')
  const condition = page.getByRole('combobox', { name: '통과 조건' })
  // A straight vertical path has a zero-width geometry box, even with a
  // visible stroke. Test the painted line and tap a little to one side.
  const pickCord = async offset => {
    await page.locator('.chassis').evaluate(async board => {
      board.scrollIntoView({ block: 'center', behavior: 'instant' })
      // Let the compositor present the scrolled board before sending input.
      await new Promise(resolve => requestAnimationFrame(() => requestAnimationFrame(resolve)))
    })
    const point = await wire.evaluate((hit, distanceFromLine) => {
      const cord = hit.parentElement.querySelector('.pb-cable-core')
      const distance = cord.getTotalLength() / 3
      const at = length => cord.getPointAtLength(length).matrixTransform(cord.getScreenCTM())
      const p = at(distance)
      const next = at(distance + 1)
      const angle = Math.atan2(next.y - p.y, next.x - p.x)
      const style = getComputedStyle(cord)
      if (style.stroke === 'none' || parseFloat(style.strokeWidth) <= 0) throw new Error('The cable is not painted')
      const check = offset => {
        const x = Math.round(p.x - Math.sin(angle) * offset)
        const y = Math.round(p.y + Math.cos(angle) * offset)
        if (document.elementFromPoint(x, y) !== hit) throw new Error('Cannot pick cable at offset ' + offset)
        return { x, y }
      }
      check(0)
      if (distanceFromLine) check(-distanceFromLine)
      return check(distanceFromLine)
    }, offset)
    assert(!await condition.evaluate(select => document.activeElement === select))
    await page.evaluate(() => {
      window.cordEvents = []
      for (const type of ['pointerdown', 'pointerup', 'click', 'focusin']) {
        document.addEventListener(type, event => {
          window.cordEvents.push([type, event.target.localName, event.target.getAttribute('class'), event.clientX, event.clientY])
        }, { capture: true, once: true })
      }
    })
    if (size === 'phone') await page.touchscreen.tap(point.x, point.y)
    else await page.mouse.click(point.x, point.y)
    try {
      await condition.and(page.locator(':focus')).waitFor({ timeout: 5000 })
      assert(await condition.evaluate(select => {
        const box = select.getBoundingClientRect()
        return box.top >= 0 && box.bottom <= innerHeight
      }), 'The focused condition is off screen')
    } catch (error) {
      console.error('Cable selection', point, await page.evaluate(() => window.cordEvents))
      throw error
    }
  }
  const send = page.getByRole('button', { name: '제출 신호 보내기' })
  assert(await send.isDisabled())
  await press(/내보냄.*작업 제출/)
  await press(/채널로 답장.*받음/)
  assert.equal(await wire.count(), 0)
  assert(await send.isDisabled(), 'An incompatible input enabled the test')
  const design = page.getByRole('button', { name: /디자인 검수팀.*받음/ })
  if (size === 'phone') await design.tap()
  else await design.press('Enter')
  await pickCord(0)
  await activate(send)
  await outcome('passed')
  const busy = page.getByRole('checkbox', { name: '검수팀 모두 바쁨' })
  await busy.check()
  await outcome('linked')
  await activate(send)
  await outcome('closed')
  await page.locator('[data-preview-stop="closed"] .pb-cable-core').waitFor()
  await shot('stopped')
  await choose('통과 조건', 'approval')
  assert.equal(await page.locator('[data-preview-stop]').count(), 0)
  await activate(send)
  await outcome('dynamic')
  await choose('통과 조건', 'any')
  await activate(send)
  await outcome('passed')

  const cable = await wire.elementHandle()
  for (const theme of THEME_PRESETS) {
    await choose('테마', theme)
    await page.waitForFunction(({ name, picture }) => {
      const root = document.documentElement
      if (picture) return root.dataset.dashboardLook === name && getComputedStyle(root).getPropertyValue('--look-panorama').includes('data:image/')
      return !root.dataset.dashboardLook && (name === 'system' || root.dataset.themePreset === name)
    }, { name: theme, picture: isPictureTheme(theme) })
    assert(await cable.evaluate(path => {
      if (!path.isConnected) return false
      const plugs = document.querySelectorAll('[data-pb-jack][data-wired="true"]')
      return plugs.length === 2 && [...plugs].every((jack, i) => {
        const p = path.getPointAtLength(i * path.getTotalLength()).matrixTransform(path.getScreenCTM())
        const box = jack.getBoundingClientRect()
        return p.x >= box.left && p.x <= box.right && p.y >= box.top && p.y <= box.bottom
      })
    }), 'The selected wire moved off a jack in ' + theme)
  }
  await cable.dispose()
  await choose('테마', 'machine')
  if (page.context().browser().browserType().name() === 'chromium') {
    await page.emulateMedia({ forcedColors: 'active' })
    await page.locator('html:not([data-dashboard-look])').waitFor()
    assert.equal(await page.getByRole('combobox', { name: '테마' }).inputValue(), 'machine')
    await outcome('passed')
    await page.emulateMedia({ forcedColors: 'none' })
    await page.locator('html[data-dashboard-look="machine"]').waitFor()
  }
  await shot('connected')
  await press('연결 해제')
  assert.equal(await wire.count(), 0)
  await press(/내보냄.*작업 제출/)
  await press(/문서 검수팀.*받음/)
  await pickCord(size === 'phone' ? 16 : 5)
  assert.equal(await page.getByRole('button', { name: /문서 검수팀.*받음/ }).getAttribute('aria-pressed'), 'true')
  await activate(page.locator('.source .pb-sock'))
  await outcome('armed')
  assert.equal(await wire.count(), 0, 'The cable intercepted a tap on the source socket')
  await press(/디자인 검수팀.*받음/)
  await outcome('linked')
  // Switch from keyboard focus back to touch or mouse on the same cable.
  const source = page.locator('.chassis .source')
  await wire.press('Enter')
  await condition.and(page.locator(':focus')).waitFor()
  await source.press('Tab')
  assert(await wire.evaluate(hit => document.activeElement === hit), 'Tab skipped the cable')
  await capture(page, size + '-patchbay-example-focus')
  await pickCord(size === 'phone' ? 16 : 5)
  // Just outside the socket is still inside the source button.
  const position = await source.evaluate(button => ({
    x: (button.clientWidth + button.querySelector('.pb-sock').offsetWidth) / 2 + 4,
    y: button.clientHeight - 5,
  }))
  if (size === 'phone') await source.tap({ position })
  else await source.click({ position })
  await outcome('armed')
  await press(/문서 검수팀.*받음/)
  await outcome('linked')
  await wire.waitFor({ state: 'attached' })

  await go('신호 추적')
  const decision = verdict => page.locator('#trace-note[data-verdict="' + verdict + '"]').waitFor()
  await decision('reject')
  await choose('판정 결과', 'waiting')
  await decision('waiting')
  await press(/사람에게 확인.*직접 요청/)
  assert.equal(await page.getByRole('button', { name: /공용 Judge/ }).count(), 0)
  await choose('판정 결과', 'all')
  await press(/14:07/)
  await decision('approve')
  await choose('테마', 'najeon')
  await shot('trace')
  await go('배선 랙')
  await choose('시험 신호', 'posts_elsewhere')
  await press('신호 시험')
  await outcome('unmatched')
  await press('예시 초기화')
  assert(await outside.isChecked())
  await go('한 가닥 잇기')
  assert.equal(await wire.count(), 0)
  assert.deepEqual(unexpected, [])
  assert.deepEqual(await page.evaluate(() => window.blockedResources), [])
  console.info('Offline Patchbay', size, 'saved rules, stopped and passing wires, decisions and themes', THEME_PRESETS.length)
}

export async function checkPatchbayComparison({ page, example, size, capture }) {
  if (size === 'phone') await page.setViewportSize({ width: 320, height: 720 })
  const unexpected = await openOfflineExample(page, example)
  const images = page.locator('figure img')
  const shot = async (first, second) => {
    await images.first().waitFor()
    const result = await images.evaluateAll(async nodes => {
      await Promise.all(nodes.map(image => image.decode()))
      return {
        fits: document.documentElement.scrollWidth <= innerWidth + 1,
        pair: nodes.map(image => [image.alt, image.naturalWidth, image.naturalHeight]),
      }
    })
    if(size==='phone')await inspectOverflow(page,'pair')
    assert(result.fits, 'Side-by-side screenshots overflowed the viewport')
    assert.deepEqual(result.pair, [first, second])
  }
  const press = button => size === 'phone' ? button.tap() : button.click()
  const preset = name => press(page.getByRole('button', { name, exact: true }))
  const choose = (name, value) => page.getByRole('combobox', { name, exact: true }).selectOption(value)
  const currentDevice = name => size === 'phone' ? [name + ' · 휴대폰', 320, 720] : [name + ' · 데스크톱', 1440, 900]
  await shot(currentDevice('상하 배선'), currentDevice('좌우 배선'))
  await capture(page, size + '-patchbay-comparison-layout')
  const dialog = page.getByRole('dialog')
  const enlarged = async index => {
    assert(await dialog.locator('img').evaluate(async (img, i) => {
      await img.decode()
      return img.currentSrc === document.querySelectorAll('figure img')[i].currentSrc
    }, index), 'Zoom did not follow the selected screenshot')
  }
  assert(await images.evaluateAll(nodes => nodes[0].currentSrc !== nodes[1].currentSrc), 'Both layouts show the same capture')
  await press(page.locator('figure button').first())
  await enlarged(0)
  await press(dialog.getByRole('button', { name: '다른 화면' }))
  await enlarged(1)
  await capture(page, size + '-patchbay-comparison-zoom')
  await press(dialog.getByRole('button', { name: /닫기/ }))
  await dialog.waitFor({ state: 'hidden' })
  await preset('승인 후 실행 비교')
  await shot(currentDevice('승인 기록'), currentDevice('후속 실행'))
  await preset('배선 배치 비교')
  await shot(currentDevice('상하 배선'), currentDevice('좌우 배선'))
  await choose('함께 보기', 'pair')
  await choose('기준 화면', 'rack-glass')
  await shot(['유리 · 데스크톱', 1440, 900], ['유리 · 휴대폰', 320, 720])
  await choose('기준 화면', 'rack-machine')
  await choose('함께 보기', 'rack-metro')
  await choose('기기', 'desktop')
  await shot(['기계 · 데스크톱', 1440, 900], ['노선도 · 데스크톱', 1440, 900])
  await preset('차단과 통과 비교')
  await choose('기기', 'phone')
  await shot(['조건 차단 · 휴대폰', 320, 720], ['조건 통과 · 휴대폰', 320, 720])
  await page.evaluate(() => window.scrollTo(0, 0))
  await capture(page, size + '-patchbay-comparison')
  await images.last().click()
  await enlarged(1)
  await page.keyboard.press('Escape')
  await dialog.waitFor({ state: 'hidden' })
  await page.getByRole('link', { name: '배선 랙', exact: true }).click()
  await page.getByRole('button', { name: '신호 시험' }).click()
  await page.locator('p[role="status"][data-outcome="matched"]').waitFor()
  await page.getByRole('link', { name: '화면 비교', exact: true }).click()
  await shot(['조건 차단 · 휴대폰', 320, 720], ['조건 통과 · 휴대폰', 320, 720])
  await choose('기준 화면', 'guided-cable-open')
  await shot(['조건 통과 · 데스크톱', 1440, 900], ['조건 통과 · 휴대폰', 320, 720])
  assert.deepEqual(unexpected, [])
  console.info('Offline Patchbay comparison', size, 'rack layouts, approval, condition, themes, zoom switch, trial')
}

async function inspectOverflow(page,id){
  const snapshot=await page.evaluate(()=>{
    const d=document.documentElement
    const offenders=[...document.querySelectorAll('body *')].flatMap(el=>{
      const r=el.getBoundingClientRect()
      if(r.right<=innerWidth+1||r.width===0||r.height===0)return []
      const style=getComputedStyle(el)
      return [[el.localName,el.getAttribute('class')?.slice(0,65),Math.round(r.left),Math.round(r.right),style.width,style.minWidth,el.scrollWidth,style.whiteSpace]]
    })
    return{width:d.scrollWidth,inner:innerWidth,client:d.clientWidth,body:document.body.scrollWidth,offenders:offenders.slice(0,24)}
  })
  console.info('PATCHBAY_SIZE '+JSON.stringify({id,...snapshot}))
}
