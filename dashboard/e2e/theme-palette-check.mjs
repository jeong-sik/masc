import assert from 'node:assert/strict'
import { readFile } from 'node:fs/promises'
import { keeperPath, patchbayPath, ROUTE } from '../src/routes/paths.ts'
import { checkRestoredPicture, resizeDashboard, setContrast, waitForColours } from './theme-inspection.mjs'
import { checkMadePalette, draftPalette } from './theme-palette-maker.mjs'
import { checkAccentPreviews } from './theme-accent-previews.mjs'

async function download(page, button) {
  const [file] = await Promise.all([page.waitForEvent('download'), button.click()])
  const data = JSON.parse(await readFile(await file.path(), 'utf8'))
  assert.equal(file.suggestedFilename(), 'masc-' + data.id + '.json')
  return data
}

async function upload(details, data) {
  await details.locator('input[type=file]').setInputFiles({
    name: data.id + '.json', mimeType: 'application/json', buffer: Buffer.from(JSON.stringify(data)),
  })
}

const tide = example => ({ ...example, id: 'tide', name: '새벽 물결', accent: '#93fdea' })

async function galleryExample(page) {
  await page.locator('.dl-trigger').click()
  const dialog = page.locator('[role=dialog].dl-gallery')
  await dialog.locator('.dl-files summary').click()
  const example = await download(page, dialog.getByRole('button', { name: '예제 받기' }))
  return { dialog, example }
}

// A separate browser context can install the same example while a draft
// stays on screen. No account navigation or shared storage is needed.
export async function useGalleryPalette(page) {
  const { dialog, example } = await galleryExample(page)
  const palette = tide(example)
  await upload(dialog.locator('.dl-files'), palette)
  await dialog.locator(`[data-theme-option="palette:${palette.id}"][aria-pressed=true]`).waitFor()
  await page.keyboard.press('Escape')
  await dialog.waitFor({ state: 'detached' })
  await page.locator(`html[data-local-palette="${palette.id}"]`).waitFor()
  return palette
}

async function checkRecovery(page, details, file, capture) {
  const key = 'masc:palette:v1:' + file.id
  const original = '{"name":"미완성"'
  await page.evaluate(({ key, original }) => localStorage.setItem(key, original), { key, original })
  await details.locator('summary').click()
  await upload(details, file)
  const row = details.getByRole('group', { name: '읽을 수 없는 팔레트 · ' + file.id })
  await row.waitFor()
  assert.match(await details.getByRole('alert').innerText(), /같은 ID/)
  await row.evaluate(node => node.scrollIntoView({ block: 'center', behavior: 'instant' }))
  await capture()
  const [backup] = await Promise.all([
    page.waitForEvent('download'), row.getByRole('button', { name: '원본 받기' }).click(),
  ])
  assert.equal(await readFile(await backup.path(), 'utf8'), original)
  assert.equal(await page.evaluate(key => localStorage.getItem(key), key), original)
  await row.getByRole('button', { name: '삭제', exact: true }).click()
  await row.getByRole('button', { name: '삭제 확인' }).click()
  await row.waitFor({ state: 'detached' })
  assert.equal(await page.evaluate(key => localStorage.getItem(key), key), null)
  await details.locator('summary').click()
}

// Two files share a title. Switch between them, export the inactive one
// and confirm its removal in another language without changing selection.
async function checkPaletteFiles(page, profile, details, first, size, capture) {
  const other = { ...first, id: 'tide-after-midnight', accent: first.action }
  const title = file => file.name + ' · ' + file.id
  const row = file => details.getByRole('group', { name: title(file), exact: true })
  const current = details.locator('[aria-current=true]')
  const selected = async file => {
    await row(file).and(current).waitFor()
    assert.equal(await current.count(), 1)
    await profile.getByRole('button', { name: title(file), exact: true, pressed: true }).waitFor()
    assert.equal(await page.locator('html').getAttribute('data-local-palette'), file.id)
  }
  const measure = async name => {
    await details.locator('.dl-files-row[role=group]').first().evaluate(el => el.scrollIntoView({ block: 'center', behavior: 'instant' }))
    const result = await profile.evaluate(async root => {
      await document.fonts.ready
      const rows = [...root.querySelectorAll('.dl-files-row[role=group]')]
      const buttons = rows.flatMap(r => [...r.querySelectorAll('button')])
      const labels = rows.map(r => {
        const name = r.querySelector('bdi').getBoundingClientRect()
        const id = r.querySelector('small').getBoundingClientRect()
        return Math.max(id.left - name.right, id.top - name.bottom)
      })
      const swatches = [...root.querySelectorAll('.dl-local-grid button')]
      const items = [...rows, ...buttons, ...swatches, root.querySelector('.dl-files')]
      return {
        width: innerWidth, scale: document.documentElement.style.getPropertyValue('--ui-scale'),
        swatches: swatches.map(button => button.getBoundingClientRect().width),
        gaps: labels, height: Math.min(...buttons.map(b => b.getBoundingClientRect().height)),
        overflow: Math.max(...items.map(el => el.scrollWidth - el.clientWidth)),
      }
    })
    console.info('Palette files', name, JSON.stringify(result))
    assert.equal(result.gaps.length, 2)
    assert.equal(result.swatches.length, result.gaps.length)
    assert(result.gaps.every(gap => gap > 0) && result.overflow === 0)
    if (size === 'phone') assert(result.height >= 44)
    await capture(page, name)
  }
  await selected(first)
  await upload(details, other)
  await selected(other)
  await profile.getByRole('button', { name: title(first), exact: true }).click()
  await selected(first)
  assert.deepEqual(await download(page, row(other).getByRole('button', { name: '내보내기' })), other)
  await measure(size + '-palette-files')
  const viewport = page.viewportSize()
  const scale = profile.getByRole('slider', { name: '전체 크기' })
  const original = await scale.inputValue()
  if (size === 'phone') {
    await resizeDashboard(page, { width: 320, height: 568 })
    await scale.press('End')
    await page.waitForFunction(value => document.documentElement.style.getPropertyValue('--ui-scale') === value,
      await scale.getAttribute('max'))
  }
  await profile.getByRole('radio', { name: 'English' }).click()
  await row(other).getByRole('button', { name: 'Remove', exact: true }).click()
  await selected(first)
  await measure(size + '-palette-remove')
  await row(other).getByRole('button', { name: 'Confirm removal' }).click()
  await row(other).waitFor({ state: 'detached' })
  await selected(first)
  assert.deepEqual(await download(page, row(first).getByRole('button', { name: 'Export' })), first)
  await profile.getByRole('radio', { name: '한국어' }).click()
  if (size === 'phone') {
    await scale.fill(original)
    await page.waitForFunction(value => document.documentElement.style.getPropertyValue('--ui-scale') === value, original)
    await resizeDashboard(page, viewport)
  }
}

export async function checkCustomPalettes(page, choose, size, capture, directory) {
  const visit = path => page.evaluate(address => { location.hash = address }, path)
  const { dialog, example } = await galleryExample(page)
  const draft = await draftPalette({ page, dialog, directory, size, capture })
  await page.keyboard.press('Escape')
  await dialog.waitFor({ state: 'detached' })
  await visit(ROUTE.accountProfile)
  const profile = page.getByTestId('account-appearance')
  const details = profile.locator('.dl-files')
  const button = name => details.getByRole('button', { name, exact: true })
  await details.locator('summary').click()
  await upload(details, draft.data)
  await checkMadePalette(page, details, draft, name => capture(page, size + '-palette-' + name))
  const palette = tide(example)
  const swatch = profile.locator('[data-theme-option="palette:tide"]')
  await upload(details, palette)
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
  if (size === 'phone') {
    await checkAccentPreviews(page, profile, choose, capture, 'palette:' + palette.id)
    await check()
  }
  await details.evaluate(node => node.scrollIntoView({ block: 'center', behavior: 'instant' }))
  await capture(page, 'routes/' + size + '/palette')
  await checkPaletteFiles(page, profile, details, palette, size, capture)
  await check()
  await upload(details, { ...palette, id: 'bad', action: palette.panel })
  await details.getByRole('alert').waitFor()
  assert.equal(await profile.locator('.dl-local-grid button').count(), 1)
  await check()
  await choose('dark')
  assert.equal(await page.locator('html[data-local-palette]').count(), 0)
  await choose('palette:tide')
  await page.reload()
  await swatch.waitFor()
  await check()
  await setContrast(page, 'more')
  await page.locator('html[data-local-palette]').waitFor({ state: 'detached' })
  await setContrast(page, 'no-preference')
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
  await checkRestoredPicture(page.locator('.dl-trigger'), palette.base)
  await choose('dark')
  const save = file => capture(page, 'routes/' + size + '/' + file)
  await checkRecovery(page, details, example, () => save('palette-recovery'))
  const other = await page.context().newPage()
  try {
    const palettes = await checkSharedStorage(page, other, example)
    await checkPlainBases({ page, other, visit, choose, palettes, capture: save })
    assert.deepEqual((await other.pageErrors()).map(e => e.message), [])
  } finally {
    await other.close()
  }
  await visit(ROUTE.lanes)
  await page.locator('.ln-spot-card').first().waitFor()
  await choose('dark')
  console.info(size, 'palette download, install, contrast, reload and removal')
}

// Click and measure in the active tab. A background tab can stop receiving
// the animation frames that determine whether its buttons are stable.
async function showTab(tab) {
  await tab.bringToFront()
  await tab.waitForFunction(() => document.visibilityState === 'visible')
}

// The other tab exists before the first import. Its next preference write
// must not erase the first file, and importing there must preserve both.
async function checkSharedStorage(page, other, example) {
  const dark = { ...example, base: 'dark', id: 'night', name: '밤바다' }
  const light = {
    base: 'light', id: 'chalk', name: '백지', background: '#ffffff', panel: '#ffffff',
    text: '#595959', accent: '#175295', action: '#8c3636',
  }
  const profile = tab => tab.getByTestId('account-appearance')
  const files = tab => profile(tab).locator('.dl-files')
  const selected = (tab, id) => profile(tab).locator('[data-theme-option="palette:' + id + '"][aria-pressed=true]').waitFor()
  await other.goto(page.url())
  await files(other).locator('summary').click()
  await showTab(page)
  await files(page).locator('summary').click()
  await upload(files(page), dark)
  await showTab(other)
  await selected(other, dark.id)
  await files(other).getByRole('group', { name: '밤바다 · night' }).and(files(other).locator('[aria-current=true]')).waitFor()
  const scale = profile(other).getByRole('slider', { name: '전체 크기' })
  const initial = await scale.inputValue()
  await scale.press('ArrowRight')
  assert.notEqual(await scale.inputValue(), initial)
  await upload(files(other), light)
  await showTab(page)
  await selected(page, light.id)
  await page.reload()
  await selected(page, light.id)
  assert.equal(await profile(page).locator('.dl-local-grid button').count(), 2)
  assert.equal(await profile(page).getByRole('slider', { name: '전체 크기' }).inputValue(), await scale.inputValue())
  await showTab(other)
  await scale.press('ArrowLeft')
  await showTab(page)
  await page.waitForFunction(value =>
    document.querySelector('[data-testid=account-appearance] input[type=range]')?.value === value, initial)
  return [dark, light]
}

async function checkPlainBases({ page, other, visit, choose, palettes, capture }) {
  await visit(patchbayPath())
  const chassis = page.locator('[data-testid=patchbay-rack-root] .pb-chassis[data-loading=false]').first()
  await chassis.waitFor()
  for (const file of palettes) {
    await choose('palette:' + file.id)
    await waitForColours(chassis)
    const colours = await chassis.evaluate(el => {
      const context = document.createElement('canvas').getContext('2d')
      const css = getComputedStyle(el)
      const hex = value => {
        context.fillStyle = value
        context.fillRect(0, 0, 1, 1)
        return '#' + [...context.getImageData(0, 0, 1, 1).data].slice(0, 3)
          .map(x => x.toString(16).padStart(2, '0')).join('')
      }
      const colour = name => hex(css.getPropertyValue(name))
      const light = name => {
        const ink = colour(name)
        const channel = offset => {
          const t = parseInt(ink.slice(offset, offset + 2), 16) / 255
          return t <= 0.04045 ? t / 12.92 : ((t + 0.055) / 1.055) ** 2.4
        }
        return channel(1) * 0.2126 + channel(3) * 0.7152 + channel(5) * 0.0722
      }
      const a = light('--fg-4')
      const b = light('--bg-4')
      return {
        background: hex(css.backgroundColor), text: hex(getComputedStyle(el.closest('.pb-root')).color),
        action: colour('--pb-primary'), contrast: (Math.max(a, b) + 0.05) / (Math.min(a, b) + 0.05),
        picture: document.documentElement.hasAttribute('data-dashboard-look'),
      }
    })
    const { contrast, ...measured } = colours
    const { background, text, action } = file
    assert.deepEqual(measured, { background, text, action, picture: false })
    assert(contrast >= 4.5, 'Secondary text on raised surface: ' + contrast)
    console.info('plain palette', file.base, 'contrast', contrast)
    if (file.base === 'dark') await capture('palette-patchbay')
  }

  await visit(keeperPath('dawn', 'portrait-candle'))
  const wall = page.locator('button.kp-shopkeeper-wall')
  await wall.click()
  const paper = page.getByRole('article', { name: '영수증 7' })
  await paper.waitFor()
  // On phones the Keeper detail replaces the top bar. Change the theme
  // from the account tab and check that the open drawer stays mounted.
  const original = await paper.elementHandle()
  for (const file of palettes) {
    await showTab(other)
    await other.getByTestId('account-appearance').locator('[data-theme-option="palette:' + file.id + '"]').click()
    await showTab(page)
    await page.locator('html[data-local-palette="' + file.id + '"]').waitFor()
    await waitForColours(wall)
    await waitForColours(paper)
    assert(await paper.evaluate((node, before) => node === before, original), 'Keep the receipt open')
    const actual = await paper.evaluate(node => {
      const css = getComputedStyle(node)
      const wall = getComputedStyle(document.querySelector('button.kp-shopkeeper-wall'))
      return [wall.backgroundColor, css.backgroundColor, css.color]
    })
    const rgb = hex => 'rgb(' + hex.slice(1).match(/../g).map(x => parseInt(x, 16)).join(', ') + ')'
    const sheet = file.base === 'dark' ? file.text : file.panel
    const ink = file.base === 'dark' ? file.panel : file.text
    assert.deepEqual(actual, [file.panel, sheet, ink].map(rgb))
    assert.equal(await wall.getAttribute('aria-expanded'), 'true')
    await paper.evaluate(node => node.scrollIntoView({ block: 'center', behavior: 'instant' }))
    await capture('receipt-' + file.base)
  }
  await original.dispose()
}
