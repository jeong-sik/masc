import assert from 'node:assert/strict'
import { THEME_PRESETS, isPictureTheme } from '../src/lib/appearance-names.ts'
import { openOfflineExample } from './offline-example.mjs'

async function checkCableFocus(wire) {
  const focus = await wire.evaluate(hit => {
    const hitStyle = getComputedStyle(hit)
    const glow = getComputedStyle(hit.parentElement.querySelector('.pb-cable-glow'))
    const core = getComputedStyle(hit.parentElement.querySelector('.pb-cable-core'))
    // Resolve the theme token and computed SVG strokes in the same colour space.
    const ctx = document.createElement('canvas').getContext('2d', { willReadFrequently: true })
    const rgba = color => {
      if (!CSS.supports('color', color)) throw new Error('Invalid cable colour ' + color)
      ctx.clearRect(0, 0, 1, 1)
      ctx.fillStyle = color
      ctx.fillRect(0, 0, 1, 1)
      return [...ctx.getImageData(0, 0, 1, 1).data]
    }
    return {
      focused: document.activeElement === hit && hit.matches(':focus-visible'),
      hitAlpha: rgba(hitStyle.stroke)[3],
      ring: rgba(glow.stroke),
      expected: rgba(hitStyle.getPropertyValue('--focus')),
      visible: glow.display !== 'none' && glow.visibility === 'visible' && Number(glow.opacity) > 0
        && Number(glow.strokeOpacity) > 0 && parseFloat(glow.strokeWidth) > parseFloat(core.strokeWidth)
        && parseFloat(glow.strokeWidth) < parseFloat(hitStyle.strokeWidth),
    }
  })
  assert(focus.focused, 'Tab skipped the cable')
  assert.equal(focus.hitAlpha, 0, 'The full cable hit area was painted')
  assert(focus.visible && focus.ring[3] > 0, 'The wire needs a visible focus ring within its hit area')
  assert.deepEqual(focus.ring, focus.expected, 'Cable focus lost the current theme colour')
}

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
  const shot = async (suffix, detail) => {
    if (detail && size === 'phone') await detail.evaluate(el => el.scrollIntoView({ block: 'start', behavior: 'instant' }))
    else await page.evaluate(() => window.scrollTo(0, 0))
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
  // This rack was mounted while hidden. Check the empty overlay before
  // attaching the first wire, which causes another socket measurement.
  const surface = page.locator('.chassis .pb-cables-svg')
  await surface.waitFor({ state: 'visible' })
  assert(await surface.evaluate(svg => {
    const box = svg.getBoundingClientRect()
    const rack = svg.parentElement.getBoundingClientRect()
    return Math.abs(box.width - rack.width) <= 1 && Math.abs(box.height - rack.height) <= 1
  }), 'The empty cable layer must fit the visible rack')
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
  const onJacks = path => {
    if (!path.isConnected) return false
    const plugs = document.querySelectorAll('[data-pb-jack][data-wired="true"]')
    return plugs.length === 2 && [...plugs].every((jack, i) => {
      const p = path.getPointAtLength(i * path.getTotalLength()).matrixTransform(path.getScreenCTM())
      const box = jack.getBoundingClientRect()
      return p.x >= box.left && p.x <= box.right && p.y >= box.top && p.y <= box.bottom
    })
  }
  if (size === 'phone') {
    const portrait = page.viewportSize()
    for (const viewport of [{ width: 700, height: 390 }, portrait]) {
      await page.setViewportSize(viewport)
      // Wait for the socket measurement too. A scaled SVG can fit the
      // page before its coordinates follow the new positions of the jacks.
      await page.waitForFunction(({ cable, width }) => {
        const svg = cable.ownerSVGElement
        const rack = svg.parentElement.getBoundingClientRect()
        const box = svg.viewBox.baseVal
        return innerWidth === width && document.documentElement.scrollWidth <= width + 1
          && Math.abs(box.width - rack.width) <= 1 && Math.abs(box.height - rack.height) <= 1
      }, { cable, width: viewport.width })
      assert(await cable.evaluate(onJacks), 'Rotating moved the selected wire off a jack at ' + viewport.width)
    }
    await outcome('passed')
  }
  for (const theme of THEME_PRESETS) {
    await choose('테마', theme)
    await page.waitForFunction(({ name, picture }) => {
      const root = document.documentElement
      if (picture) return root.dataset.dashboardLook === name && getComputedStyle(root).getPropertyValue('--look-panorama').includes('data:image/')
      return !root.dataset.dashboardLook && (name === 'system' || root.dataset.themePreset === name)
    }, { name: theme, picture: isPictureTheme(theme) })
    assert(await cable.evaluate(onJacks), 'The selected wire moved off a jack in ' + theme)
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
  await checkCableFocus(wire)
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

  await go('작업 분리')
  await outcome('original')
  await press('초안에서 분리')
  const result = page.locator('p[role="status"][data-outcome]:visible strong')
  assert.equal(await result.innerText(), 'code-check')
  const highlighted = page.locator('.pb-split-path[data-tested="true"] > strong')
  assert.equal(await highlighted.innerText(), 'code-check')
  await choose('테마', 'glass')
  await press('다른 대화에 게시')
  assert.equal(await result.innerText(), 'team-check')
  assert.equal(await highlighted.innerText(), 'team-check')
  await press('분리 되돌리기')
  assert.equal(await highlighted.count(), 0)
  await press('코드 실행')
  assert.equal(await result.innerText(), 'team-check')
  await choose('분리할 작업', 'posts_elsewhere')
  await choose('새 케이블의 심판', 'channel-check')
  await press('초안에서 분리')
  assert.equal(await result.innerText(), 'channel-check')
  assert.equal(await highlighted.innerText(), 'channel-check')
  await shot('split', page.getByRole('group', { name: '분리한 초안' }))
  await press('같은 대화에 게시')
  assert.equal(await result.innerText(), 'team-check')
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
  const openers = page.locator('figure button')
  const shot = async (first, second) => {
    await images.first().waitFor()
    const result = await images.evaluateAll(async nodes => {
      await Promise.all(nodes.map(image => image.decode()))
      return {
        fits: document.documentElement.scrollWidth <= innerWidth + 1,
        distinct: nodes[0].currentSrc !== nodes[1].currentSrc,
        pair: nodes.map(image => [image.alt, image.naturalWidth, image.naturalHeight]),
      }
    })
    assert(result.fits, 'Side-by-side screenshots overflowed the viewport')
    assert.deepEqual(result.pair, [first, second])
    assert(result.distinct, first[0] + ' and ' + second[0] + ' show the same capture')
  }
  const press = button => size === 'phone' ? button.tap() : button.click()
  const preset = name => press(page.getByRole('button', { name, exact: true }))
  const choose = (name, value) => page.getByRole('combobox', { name, exact: true }).selectOption(value)
  const currentDevice = name => size === 'phone' ? [name + ' · 휴대폰', 320, 720] : [name + ' · 데스크톱', 1440, 900]
  await shot(currentDevice('상하 배선'), currentDevice('좌우 배선'))
  if (size === 'phone') {
    for (const name of ['기준 화면', '함께 보기']) {
      const picker = page.getByRole('combobox', { name, exact: true })
      await picker.scrollIntoViewIfNeeded()
      assert(await picker.evaluate(select => {
        const { left, right, top, height } = select.getBoundingClientRect()
        const arrow = document.elementFromPoint(right - 8, top + height / 2)
        return left >= 0 && right <= innerWidth && arrow === select
      }), 'The picker arrow must be reachable on the phone for ' + name)
    }
    await page.evaluate(() => window.scrollTo(0, 0))
  }
  await capture(page, size + '-patchbay-comparison-layout')
  const dialog = page.getByRole('dialog')
  const enlarged = async index => {
    const name = await images.nth(index).getAttribute('alt')
    const viewer = page.getByRole('dialog', { name, exact: true })
    await viewer.getByText(name, { exact: true }).waitFor()
    assert(await viewer.getByRole('img', { name, exact: true }).evaluate(async (img, i) => {
      await img.decode()
      return img.currentSrc === document.querySelectorAll('figure img')[i].currentSrc
    }, index), 'Zoom did not follow the selected screenshot')
    return name
  }
  const openZoom = async (index, activate) => {
    // Record the title when focus enters, before a later render can fix a
    // missing or stale announcement.
    await page.locator('dialog').evaluate(viewer => {
      window.titleAtFocus = null
      viewer.addEventListener('focusin', () => {
        window.titleAtFocus = document.getElementById(viewer.getAttribute('aria-labelledby'))?.innerText
      }, { once: true })
    })
    await activate(openers.nth(index))
    const title = await enlarged(index)
    assert.equal(await page.evaluate(() => window.titleAtFocus), title, 'Zoom took focus before its title was ready')
  }
  const closedOn = async opener => {
    await dialog.waitFor({ state: 'hidden' })
    assert(await opener.evaluate(button => document.activeElement === button), 'Zoom lost focus on its original opener')
  }
  await openZoom(0, press)
  await press(dialog.getByRole('button', { name: '다른 화면' }))
  await enlarged(1)
  await capture(page, size + '-patchbay-comparison-zoom')
  await press(dialog.getByRole('button', { name: /닫기/ }))
  await closedOn(openers.first())
  await preset('승인 후 실행 비교')
  await shot(currentDevice('승인 기록'), currentDevice('후속 실행'))
  await preset('작업별 심판 비교')
  await shot(currentDevice('전용 심판 만들기'), currentDevice('작업별 심판 연결'))
  await preset('한 작업 분리 비교')
  await shot(currentDevice('분리 미리보기'), currentDevice('작업을 나눈 초안'))
  await preset('겹침 풀기 비교')
  await shot(currentDevice('작업이 겹친 선'), currentDevice('겹침을 푼 선'))
  await preset('편집 범위 비교')
  await shot(currentDevice('전체 모듈'), currentDevice('좌우 배선'))
  await capture(page, size + '-patchbay-comparison-edit')
  await choose('함께 보기', 'rack-large-text')
  await shot(currentDevice('전체 모듈'), currentDevice('좌우 배선 135%'))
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
  await openZoom(1, button => button.press('Enter'))
  await page.keyboard.press('Escape')
  await closedOn(openers.last())
  await page.getByRole('link', { name: '배선 랙', exact: true }).click()
  await page.getByRole('button', { name: '신호 시험' }).click()
  await page.locator('p[role="status"][data-outcome="matched"]').waitFor()
  await page.getByRole('link', { name: '화면 비교', exact: true }).click()
  await shot(['조건 차단 · 휴대폰', 320, 720], ['조건 통과 · 휴대폰', 320, 720])
  await choose('기준 화면', 'guided-cable-open')
  await shot(['조건 통과 · 데스크톱', 1440, 900], ['조건 통과 · 휴대폰', 320, 720])
  assert.deepEqual(unexpected, [])
  console.info('Offline Patchbay comparison', size, 'rack layouts, edit scopes, large text, approval, condition, themes, zoom switch, trial')
}
