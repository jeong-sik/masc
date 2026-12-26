import assert from 'node:assert/strict'
import { readFile } from 'node:fs/promises'
import { ROUTE } from '../src/routes/paths.ts'

async function download(page, button) {
  const [file] = await Promise.all([page.waitForEvent('download'), button.click()])
  const data = JSON.parse(await readFile(await file.path(), 'utf8'))
  assert.equal(file.suggestedFilename(), 'masc-' + data.id + '.json')
  return data
}

export async function checkCustomPalettes(page, choose, size, capture) {
  const visit = path => page.evaluate(address => { location.hash = address }, path)
  const trigger = page.locator('.dl-trigger')
  await trigger.click()
  const dialog = page.locator('[role=dialog].dl-gallery')
  await dialog.locator('.dl-files summary').click()
  const example = await download(page, dialog.getByRole('button', { name: '예제 받기' }))
  await page.keyboard.press('Escape')
  await dialog.waitFor({ state: 'detached' })
  await visit(ROUTE.accountProfile)
  const profile = page.getByTestId('account-appearance')
  const details = profile.locator('.dl-files')
  const button = name => details.getByRole('button', { name, exact: true })
  const upload = data => details.locator('input[type=file]').setInputFiles({
    name: 'palette.json', mimeType: 'application/json', buffer: Buffer.from(JSON.stringify(data)),
  })
  await details.locator('summary').click()
  const palette = { ...example, id: 'tide', name: '새벽 물결', accent: '#93fdea' }
  const swatch = profile.locator('[data-theme-option="palette:tide"]')
  await upload(palette)
  await swatch.waitFor()
  assert.equal(await swatch.getAttribute('aria-pressed'), 'true')
  assert.deepEqual(await download(page, button('내보내기')), palette)

  const check = async () => {
    const current = await page.evaluate(() => {
      const root = document.documentElement
      const css = getComputedStyle(root)
      const val = key => css.getPropertyValue(key).trim()
      return {
        id: root.dataset.localPalette, base: root.dataset.dashboardLook, accent: val('--brass-1'),
        action: val('--cta-bg'), background: val('--bg-0'),
        chrome: document.querySelector('meta[name="theme-color"]').content,
      }
    })
    const { id, base, accent, action, background } = palette
    assert.deepEqual(current, { id, base, accent, action, background, chrome: background })
  }
  await check()
  await details.evaluate(node => node.scrollIntoView({ block: 'center', behavior: 'instant' }))
  await capture(page, 'routes/' + size + '/palette')
  await upload({ ...palette, id: 'bad', action: palette.panel })
  await details.getByRole('alert').waitFor()
  assert.equal(await profile.locator('.dl-local-grid button').count(), 1)
  await check()
  await choose('dark')
  assert.equal(await page.locator('html[data-local-palette]').count(), 0)
  await choose('palette:tide')
  await page.reload()
  await swatch.waitFor()
  await check()
  await page.emulateMedia({ contrast: 'more' })
  await page.locator('html[data-local-palette]').waitFor({ state: 'detached' })
  await page.emulateMedia({ contrast: 'no-preference' })
  await page.locator('html[data-local-palette=tide]').waitFor()
  await check()

  await details.locator('summary').click()
  await button('삭제').click()
  await button('취소').click()
  await check()
  await button('삭제').click()
  await button('삭제 확인').click()
  await swatch.waitFor({ state: 'detached' })
  await page.reload()
  await profile.locator('[data-theme-option="' + palette.base + '"][aria-pressed=true]').waitFor()
  assert.equal(await page.locator('html[data-local-palette]').count(), 0)
  assert.equal(await swatch.count(), 0)
  await choose('dark')
  await visit(ROUTE.lanes)
  await page.locator('.ln-spot-card').first().waitFor()
  console.info(size, 'palette download, install, contrast, reload and removal')
}
