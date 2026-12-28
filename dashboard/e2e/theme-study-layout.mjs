import assert from 'node:assert/strict'
import { resizeDashboard, waitForColours } from './theme-inspection.mjs'

async function geometry(panel) {
  await waitForColours(panel)
  return panel.evaluate(el => {
    const stage = document.querySelector('.ap-stage').getBoundingClientRect()
    const box = el.getBoundingClientRect()
    return {
      workRight: stage.right, workWidth: stage.width,
      left: box.left, right: innerWidth - box.right, top: box.top, bottom: innerHeight - box.bottom,
      modal: el.getAttribute('aria-modal'), overflow: el.scrollWidth - el.clientWidth,
    }
  })
}

export async function checkStudyLayout({ page, mobile, panel, picked, filter, capture, press }) {
  const original = await picked.elementHandle()
  const first = await geometry(panel)
  assert(first.overflow <= 0, JSON.stringify(first))
  if (mobile) {
    assert(first.modal === 'true' && first.top > 0 && Math.abs(first.bottom) < 1, JSON.stringify(first))
    await press('퀴즈 크게 보기')
    const expanded = await geometry(panel)
    assert(expanded.top < first.top && Math.abs(expanded.bottom) < 1, JSON.stringify(expanded))
    await capture(page, 'phone-study-expanded')
    await press('퀴즈 줄이기')
  } else {
    assert(first.modal === null && first.left > 0 && first.left < first.workRight && Math.abs(first.right) < 1, JSON.stringify(first))
    const workspace = page.url()
    await picked.press('2')
    await press('사이드바에 고정')
    const pinned = await geometry(panel)
    assert.equal(page.url(), workspace, 'Typing a number on a choice must not switch workspaces')
    assert(pinned.workRight <= pinned.left + 1 && pinned.workWidth > 0 && pinned.workWidth < first.workWidth, JSON.stringify(pinned))
    const before = await filter.inputValue()
    await filter.fill('study')
    await filter.fill(before)
    assert(await filter.evaluate(el => document.activeElement === el), 'Can edit the workspace beside the quiz')
    await capture(page, 'desktop-study-pinned')
    await press('집중 모드')
    const focused = await geometry(panel)
    assert(focused.modal === 'true' && Math.abs(focused.left - focused.right) < 1, JSON.stringify(focused))
    assert(await filter.evaluate(el => {
      const rect = el.getBoundingClientRect()
      return !el.contains(document.elementFromPoint(rect.left + rect.width / 2, rect.top + rect.height / 2))
    }), 'Focus mode covers the workspace')
    await capture(page, 'desktop-study-focus')
    await press('작업 화면으로 돌아가기')
    const restored = await geometry(panel)
    assert.equal(restored.workWidth, pinned.workWidth)
    await press('고정 해제')
    // The picker is a separate portal. Resizing the panel underneath it
    // should not take the next keystroke or re-open the workspace early.
    const desktop = page.viewportSize()
    await page.locator('.dl-trigger').click()
    const picker = page.locator('.dl-gallery')
    await picker.locator(':focus').waitFor()
    await resizeDashboard(page, { width: 390, height: 844 })
    await panel.getByRole('button', { name: '퀴즈 크게 보기' }).waitFor()
    assert(await picker.evaluate(el => el.contains(document.activeElement)))
    await page.keyboard.press('Escape')
    await picker.waitFor({ state: 'detached' })
    assert(await panel.evaluate(el => el.contains(document.activeElement)))
    await resizeDashboard(page, desktop)
    await panel.getByRole('button', { name: '사이드바에 고정' }).waitFor()
  }
  assert.deepEqual(await geometry(panel), first)
  assert(await picked.evaluate((el, prior) => el === prior && el.getAttribute('aria-pressed') === 'true', original))
  await original.dispose()
  console.info('study layout', mobile ? 'sheet' : 'drawer', first)
}
