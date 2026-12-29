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
  const press = name => page.getByRole('button', { name, exact: typeof name === 'string' }).click()
  const choose = (name, value) => page.getByRole('combobox', { name, exact: true }).selectOption(value)
  const shot = async suffix => {
    await page.evaluate(() => window.scrollTo(0, 0))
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
  // A straight vertical path has a zero-width geometry box, even with a
  // visible stroke. Pick the painted cord and verify its actual action.
  const pickCord = async () => {
    await page.locator('.chassis').evaluate(board => board.scrollIntoView({ block: 'center', behavior: 'instant' }))
    const point = await wire.evaluate(hit => {
      const cord = hit.parentElement.querySelector('.pb-cable-core')
      const p = cord.getPointAtLength(cord.getTotalLength() / 3).matrixTransform(cord.getScreenCTM())
      const style = getComputedStyle(cord)
      if (style.stroke === 'none' || parseFloat(style.strokeWidth) <= 0 || document.elementFromPoint(p.x, p.y) !== hit) {
        throw new Error('The painted cable is not selectable')
      }
      return { x: p.x, y: p.y }
    })
    if (size === 'phone') await page.touchscreen.tap(point.x, point.y)
    else await page.mouse.click(point.x, point.y)
    await page.getByRole('combobox', { name: '통과 조건' }).and(page.locator(':focus')).waitFor()
  }
  const send = page.getByRole('button', { name: '제출 신호 보내기' })
  assert(await send.isDisabled())
  await press(/내보냄.*작업 제출/)
  await press(/채널로 답장.*받음/)
  assert.equal(await wire.count(), 0)
  assert(await send.isDisabled(), 'An incompatible input enabled the test')
  await page.getByRole('button', { name: /디자인 검수팀.*받음/ }).press('Enter')
  await pickCord()
  await send.click()
  await outcome('passed')
  const busy = page.getByRole('checkbox', { name: '검수팀 모두 바쁨' })
  await busy.check()
  await outcome('linked')
  await send.click()
  await outcome('closed')
  await page.locator('[data-preview-stop="closed"] .pb-cable-core').waitFor()
  await shot('stopped')
  await choose('통과 조건', 'approval')
  assert.equal(await page.locator('[data-preview-stop]').count(), 0)
  await send.click()
  await outcome('dynamic')
  await choose('통과 조건', 'any')
  await send.click()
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
  await pickCord()
  assert.equal(await page.getByRole('button', { name: /문서 검수팀.*받음/ }).getAttribute('aria-pressed'), 'true')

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
    assert(result.fits, 'Side-by-side screenshots overflowed the viewport')
    assert.deepEqual(result.pair, [first, second])
  }
  await shot(['유리 · 데스크톱', 1440, 900], ['유리 · 휴대폰', 320, 720])
  const choose = (name, value) => page.getByRole('combobox', { name, exact: true }).selectOption(value)
  await choose('기준 화면', 'rack-machine')
  await choose('함께 보기', 'rack-metro')
  await choose('기기', 'desktop')
  await shot(['기계 · 데스크톱', 1440, 900], ['노선도 · 데스크톱', 1440, 900])
  await page.getByRole('button', { name: '차단과 통과 비교' }).click()
  await choose('기기', 'phone')
  await shot(['조건 차단 · 휴대폰', 320, 720], ['조건 통과 · 휴대폰', 320, 720])
  await page.evaluate(() => window.scrollTo(0, 0))
  await capture(page, size + '-patchbay-comparison')
  await images.last().click()
  const dialog = page.getByRole('dialog')
  await dialog.locator('img').evaluate(img => img.decode())
  await page.keyboard.press('Escape')
  await dialog.waitFor({ state: 'hidden' })
  await choose('기준 화면', 'guided-cable-open')
  await shot(['조건 통과 · 데스크톱', 1440, 900], ['조건 통과 · 휴대폰', 320, 720])
  await page.getByRole('link', { name: '배선 랙', exact: true }).click()
  await page.getByRole('button', { name: '신호 시험' }).click()
  await page.locator('p[role="status"][data-outcome="matched"]').waitFor()
  await page.getByRole('link', { name: '화면 비교', exact: true }).click()
  await shot(['조건 통과 · 데스크톱', 1440, 900], ['조건 통과 · 휴대폰', 320, 720])
  assert.deepEqual(unexpected, [])
  console.info('Offline Patchbay comparison', size, 'theme switch, condition comparison, zoom, trial')
}
