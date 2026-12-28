import assert from 'node:assert/strict'
import { readFile } from 'node:fs/promises'
import { join } from 'node:path'
import { resizeDashboard, setContrast, waitForColours } from './theme-inspection.mjs'
import { checkPaletteConsumers } from './theme-routes.mjs'

async function save(page, button, directory) {
  const [file] = await Promise.all([page.waitForEvent('download'), button.click()])
  const path = join(directory, file.suggestedFilename())
  await file.saveAs(path)
  return JSON.parse(await readFile(path, 'utf8'))
}

async function measure(maker) {
  return maker.evaluate(async root => {
    await document.fonts.ready
    const controls = [...root.querySelectorAll('input, select, button')]
    const boxes = controls.map(el => el.getBoundingClientRect())
    const overlap = boxes.some((a, i) => boxes.slice(i + 1).some(b =>
      a.left < b.right && a.right > b.left && a.top < b.bottom && a.bottom > b.top))
    const fields = [...root.querySelectorAll('.dl-color input[type="text"]')]
    const sample = root.querySelector('.dl-maker-sample')
    const panel = sample.querySelector('div')
    const action = panel.querySelector('b')
    const colors = [
      getComputedStyle(sample).backgroundColor, getComputedStyle(panel).backgroundColor,
      getComputedStyle(panel).color, getComputedStyle(panel.querySelector('span')).color,
      getComputedStyle(action).backgroundColor, getComputedStyle(action).color,
    ]
    const covered = controls.filter(el => {
      el.scrollIntoView({ block: 'center', behavior: 'instant' })
      const rect = el.getBoundingClientRect()
      return !el.contains(document.elementFromPoint(rect.x + rect.width / 2, rect.y + rect.height / 2))
    })
    return {
      covered: covered.map(el => el.getAttribute('aria-label') || el.tagName),
      width: innerWidth, scale: document.documentElement.style.getPropertyValue('--ui-scale'),
      smallest: Math.min(...boxes.map(rect => Math.min(rect.height, rect.width))),
      clipped: Math.max(root.scrollWidth - root.clientWidth, ...fields.map(el => el.scrollWidth - el.clientWidth)),
      overlap, colors,
    }
  })
}

// Start in the top-bar picker, use the downloaded spec to make a file and
// open that same file from the account page. Drafts never touch live colours.
export async function draftPalette({ page, dialog, directory, size, capture }) {
  const read = () => page.evaluate(() => [
    localStorage.getItem('masc:user-prefs:v1'), document.documentElement.dataset.localPalette,
    document.documentElement.dataset.themePreset, getComputedStyle(document.documentElement).getPropertyValue('--bg-1'),
  ])
  const before = await read()
  await dialog.getByRole('button', { name: '직접 만들기' }).click()
  const maker = dialog.locator('.dl-maker')
  const schema = await save(page, maker.getByRole('button', { name: '제작 규격 받기' }), directory)
  const example = schema.examples.find(p => p.base === (size === 'desktop' ? 'glass' : 'quiet'))
  const identity = size === 'desktop' ? { id: 'reef-sunset', name: '산호 노을' } : { id: 'morning-ripple', name: '아침 물결' }
  const file = { ...example, ...identity, accent: example.action, action: example.accent }
  const edit = (name, value) => maker.getByRole('textbox', { name, exact: true }).fill(value)
  const base = maker.locator('select')
  await base.selectOption(file.base)
  await edit('팔레트 ID', file.id)
  await edit('팔레트 이름', file.name)
  await edit('강조', file.accent)
  const download = maker.getByRole('button', { name: 'JSON 받기' })
  const saveDraft = maker.getByRole('button', { name: '저장하고 적용' })
  const field = maker.getByRole('textbox', { name: '버튼', exact: true })
  const correct = async label => {
    await field.focus()
    await maker.evaluate(async el => {
      await document.fonts.ready
      el.scrollIntoView({ block: 'end', behavior: 'instant' })
    })
    const position = async stage => {
      const result = await field.evaluate(async el => {
      await new Promise(resolve => requestAnimationFrame(resolve))
      if (document.activeElement !== el) throw Error('Lost colour input focus')
      const { left, top } = el.getBoundingClientRect()
      const gallery = el.closest('.dl-gallery')
      const css = el => getComputedStyle(el)
      const parts = [gallery, gallery.querySelector('.dl-heading'), gallery.querySelector('.dl-gallery-body'), gallery.querySelector('.dl-pictures'), gallery.querySelector('.dl-files'), gallery.querySelector('.dl-maker'), ...gallery.querySelector('.dl-maker').children, el, gallery.querySelector('.dl-maker-sample')]
      const layout = parts.map(el => {
        const box = el.getBoundingClientRect()
        return [el.className, box.top, box.height, box.width, el.scrollTop, el.scrollHeight, css(el).fontSize, css(el).lineHeight]
      })
      return { left, top, transform: css(gallery).transform, layout, viewport: [innerHeight,scrollY], fonts:document.fonts.status }
      })
      console.info('WebKit layout',label,stage,JSON.stringify(result))
      return {left:result.left,top:result.top}
    }
    const before = await position('start')
    const points = []
    for (const value of ['#', file.panel]) {
      await field.fill(value)
      assert(await download.isDisabled() && await saveDraft.isDisabled())
      assert(await maker.locator('.dl-maker-sample').isHidden())
      assert.equal(await field.getAttribute('aria-invalid'), 'true')
      points.push(await position(value))
    }
    await field.fill(file.action)
    const fixed = await position('fixed')
    await field.fill(file.panel)
    const again = await position('bad')
    await capture(page, label + '-palette-contrast')
    const shot = await position('shot')
    await field.fill(file.action)
    await maker.locator('.dl-maker-sample').waitFor()
    assert.equal(await field.getAttribute('aria-invalid'), 'false')
    const valid = await position('valid')
    await field.fill('#')
    const incomplete = await position('short')
    await field.fill(file.action)
    const restored = await position('restored')
    console.info('Palette edit', label, JSON.stringify({ before, points: [...points,fixed,again,shot,valid,incomplete,restored] }))
    for(const point of [...points,fixed,again,shot,valid,incomplete,restored]){
      if(point.left !== before.left || point.top !== before.top) process.exitCode = 1
    }
  }
  await correct(size)
  const viewport = page.viewportSize()
  const inspect = async label => {
    const metrics = await measure(maker)
    console.info('Palette maker', label, JSON.stringify(metrics))
    assert.deepEqual(metrics.covered, [])
    assert.equal(metrics.overlap, false)
    assert.equal(metrics.clipped, 0)
    if (size === 'phone') assert(metrics.smallest >= 44)
    await maker.evaluate(el => el.scrollIntoView({ block: 'end', behavior: 'instant' }))
    await capture(page, label)
    return metrics.colors
  }
  const colors = await inspect(size + '-palette-maker')
  if (size === 'phone') {
    await resizeDashboard(page, { width: 320, height: 568 })
    await correct('narrow')
    assert.deepEqual(await inspect('narrow-palette-maker'), colors)
    await resizeDashboard(page, viewport)
  }
  const data = await save(page, download, directory)
  assert.deepEqual(data, file)
  assert.deepEqual(await read(), before)
  return { data, colors }
}

// No plug-in registration or parent classes. These are the public tokens a
// late-mounted custom element gets across the shadow boundary.
export async function checkMadePalette(page, details, draft, capture) {
  const root = page.locator('html')
  const selected = root.and(page.locator(`[data-local-palette="${draft.data.id}"]`))
  await selected.waitFor()
  const mount = await page.evaluateHandle(() => {
    const host = document.createElement('aside')
    host.inert = true
    host.style.cssText = 'position:fixed;pointer-events:none'
    const panel = document.createElement('article')
    panel.style.cssText = 'background:var(--bg-1);color:var(--fg-1)'
    const accent = document.createElement('em')
    accent.style.color = 'var(--brass-1)'
    const action = document.createElement('button')
    action.style.cssText = 'background:var(--cta-bg);color:var(--cta-fg)'
    host.style.backgroundColor = 'var(--bg-0)'
    panel.append(accent, action)
    host.attachShadow({ mode: 'open' }).append(panel)
    document.body.append(host)
    return { host, panel, accent, action }
  })
  const sample = async () => {
    await waitForColours(mount)
    return mount.evaluate(({ host, panel, accent, action }) => [
      getComputedStyle(host).backgroundColor, getComputedStyle(panel).backgroundColor,
      getComputedStyle(panel).color, getComputedStyle(accent).color,
      getComputedStyle(action).backgroundColor, getComputedStyle(action).color,
    ])
  }
  try {
    const colors = await sample()
    assert.deepEqual(colors, draft.colors)
    await setContrast(page, 'more')
    await selected.waitFor({ state: 'detached' })
    assert.notDeepEqual(await sample(), colors)
    await setContrast(page, 'no-preference')
    await selected.waitFor()
    assert.deepEqual(await sample(), colors)
    await checkPaletteConsumers(page, colors.slice(-2), capture)
    await details.locator('summary').click()
    await details.getByRole('button', { name: '삭제', exact: true }).click()
    await details.getByRole('button', { name: '삭제 확인' }).click()
    await selected.waitFor({ state: 'detached' })
    assert.equal(await root.getAttribute('data-theme-preset'), draft.data.base)
    assert.notDeepEqual(await sample(), colors)
    console.info('Imported palette at shadow root', draft.data.base, JSON.stringify(colors))
  } finally {
    await mount.evaluate(({ host }) => host.remove())
    await mount.dispose()
  }
}
