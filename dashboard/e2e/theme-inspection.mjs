import assert from 'node:assert/strict'
import { PICTURE_THEMES, THEME_PRESETS, isPictureTheme } from '../src/lib/appearance-names.ts'

/**
 * Fills a page with this HTML and waits for the first paint of the page. Playwright lets Chromium take a picture
 * without waiting for a frame, and a new page that has none yet refuses it at once with "Unable to capture screenshot".
 * A page that is filled again has painted before, and nothing waits for the new HTML.
 * https://github.com/microsoft/playwright/issues/44327
 */
export async function showPage(page, html) {
  await page.setContent(html)
  await page.waitForFunction(() => performance.getEntriesByType('paint').length > 0)
}

export function isMacWebKit(page) {
  return process.platform === 'darwin' && page.context().browser().browserType().name() === 'webkit'
}

// WebKit on a Mac sends Tab only to fields. Option-Tab visits buttons too, as
// it does in Safari unless a person changes the setting.
export function tabKey(page, { back = false } = {}) {
  return (isMacWebKit(page) ? 'Alt+' : '') + (back ? 'Shift+Tab' : 'Tab')
}

/** All of it is in the window, and nothing lies on it or cuts it off. This is asked before a click, since Playwright
 *  scrolls to what it clicks and a person has to do that by hand. `foot` is how much of its lower edge may be covered. */
export function fullyVisible(element, foot = 0) {
  const { left, right, top, bottom } = element.getBoundingClientRect()
  const [x, y] = [(left + right) / 2, (top + bottom) / 2]
  return [[x, top + 1], [x, bottom - foot - 1], [left + 1, y], [right - 1, y]]
    .every(([at, down]) => element.contains(document.elementFromPoint(at, down)))
}

// WebKit can report the new innerWidth while the shell still paints the
// previous frame. Read control bounds only after both surfaces have resized.
export async function resizeDashboard(page, viewport) {
  await page.setViewportSize(viewport)
  await page.waitForFunction(({ width, height }) => {
    const shell = document.querySelector('.ap-shell')
    return innerWidth === width && innerHeight === height
      && shell?.clientWidth === width && shell.clientHeight === height
  }, viewport)
}

export async function checkLanesControls(page, { singleRow }) {
  const toolbar = page.locator('.ln-hero')
  await toolbar.getByTestId('lanes-open-practice').waitFor()
  const layout = await toolbar.evaluate(async bar => {
    await document.fonts.ready
    const bounds = bar.getBoundingClientRect()
    const minimum = parseFloat(getComputedStyle(bar).getPropertyValue('--mobile-touch-target-min'))
    const controls = [...bar.querySelectorAll('a,button')]
    const boxes = controls.map(el => el.getBoundingClientRect())
    const reachable = boxes.every((rect, index) =>
      rect.width >= minimum && rect.height >= minimum && rect.left >= 0 && rect.right <= innerWidth
      && controls[index].contains(document.elementFromPoint(rect.left + rect.width / 2, rect.top + rect.height / 2)))
    const overlap = boxes.some((a, i) => boxes.slice(i + 1).some(b =>
      a.left < b.right && b.left < a.right && a.top < b.bottom && b.top < a.bottom))
    return {
      choice: document.documentElement.dataset.themePreset, viewport: innerWidth, height: bounds.height,
      count: boxes.length, reachable, overlap, overflow: bar.scrollWidth - bar.clientWidth,
      oneRow: Math.max(...boxes.map(r => r.top)) < Math.min(...boxes.map(r => r.bottom)),
    }
  })
  console.info('Lanes controls', JSON.stringify(layout))
  assert.equal(layout.count, 4, 'Patchbay, list, practice and refresh')
  assert(layout.reachable && !layout.overlap && layout.overflow <= 0, JSON.stringify(layout))
  if (singleRow) assert(layout.oneRow, 'The view switch and actions have room to share a row')
}

// A fresh media query can match even when the already mounted document
// received no change event. Check both before measuring the themed UI.
export async function setContrast(page, contrast) {
  const high = contrast === 'more'
  const probe = await page.evaluateHandle(() => {
    const query = matchMedia('(prefers-contrast: more)')
    const values = [query.matches]
    const observe = event => values.push(event.matches)
    query.addEventListener('change', observe)
    const read = () => ({
      light: matchMedia('(prefers-color-scheme: light)').matches,
      fresh: matchMedia(query.media).matches, mounted: query.matches, events: values,
    })
    return { query, values, read, observe }
  })
  try {
    const light = await page.evaluate(() => matchMedia('(prefers-color-scheme: light)').matches)
    await page.emulateMedia({ contrast })
    // Reading the live query's matches property can update its cached value
    // before the browser dispatches change. Observe the event first.
    const change = await page.waitForFunction(({ values }) => values.length > 1, probe)
    await change.dispose()
    const result = await probe.evaluate(p => p.read())
    assert.deepEqual(result, { light, fresh: high, mounted: high, events: [!high, high] },
      'Changing native contrast to ' + contrast + ': ' + JSON.stringify(result))
    console.info('System display', { contrast }, result)
  } catch (error) {
    if (!page.isClosed()) console.error('Contrast transition failed', contrast, await probe.evaluate(p => p.read()))
    throw error
  } finally {
    await probe.evaluate(({ query, observe }) => query.removeEventListener('change', observe))
    await probe.dispose()
  }
}

// A restored preference can arrive before the first frame using it. Test
// the control in that document without letting a locator scroll it into view.
export async function checkRestoredPicture(button, picture) {
  const page = button.page()
  const control = await button.evaluateHandle(node => {
    const state = { node, frame: null, visible: document.visibilityState }
    requestAnimationFrame(time => { state.frame = time })
    return state
  })
  try {
    console.info('Restoring picture', picture, await control.evaluate(state => state.visible))
    const ready = await page.waitForFunction(({ control, picture }) => {
      const { node, frame } = control
      if (!node.isConnected) throw new Error('Restoring the picture replaced the button')
      if (frame === null || document.visibilityState !== 'visible') return false
      if (document.documentElement.dataset.dashboardLook !== picture) return false
      const stage = getComputedStyle(document.querySelector('.ap-stage'), '::before')
      if (stage.display === 'none' || stage.backgroundImage === 'none') return false
      const rect = node.getBoundingClientRect()
      const hit = document.elementFromPoint(rect.left + rect.width / 2, rect.top + rect.height / 2)
      return node.contains(hit) && !node.disabled && { frame, width: innerWidth, picture }
    }, { control, picture })
    console.info('Restored picture and reachable control', await ready.jsonValue())
    await ready.dispose()
  } finally {
    await control.dispose()
  }
}

// Replacing a transition cancels its finished promise. Read the frame
// after all current transitions on the sampled nodes have settled.
export async function waitForColours(target) {
  await target.evaluate(async subject => {
    const nodes = subject instanceof Element ? [subject] : Object.values(subject)
    const deadline = performance.now() + 10_000
    do {
      await new Promise(resolve => requestAnimationFrame(resolve))
      const loading = document.documentElement.dataset.dashboardLookLoading === 'true'
      const transitioning = nodes.some(node => node.getAnimations().some(effect =>
        effect instanceof CSSTransition && (effect.pending || effect.playState === 'running')))
      if (!loading && !transitioning) return
    } while (performance.now() < deadline)
    throw new Error(
      (document.documentElement.dataset.dashboardLookLoading === 'true'
        ? 'Look stylesheet did not finish loading on '
        : 'CSS transitions did not settle on ')
      + nodes.map(node => node.tagName + '.' + node.className),
    )
  })
}

export async function inspect(page, mobile) {
  await waitForColours(page.locator('.ap-topbar'))
  return page.evaluate(async small => {
    const root = document.documentElement
    const css = getComputedStyle(root)
    const find = selector => {
      const el = document.querySelector(selector)
      if (!el) throw new Error('Missing ' + selector)
      return el
    }
    const header = find('.ap-topbar')
    const parts = ['.ap-topbar', '.ap-main', small ? '.ap-mobile-bar' : '.ap-rail', '.dl-trigger']
    for (const selector of parts) {
      const el = find(selector)
      const r = el.getBoundingClientRect()
      if (r.left < 0 || r.right > innerWidth || r.width <= 0 || r.height <= 0) {
        throw new Error(selector + ' is outside the viewport')
      }
    }
    const ctx = document.createElement('canvas').getContext('2d')
    const luminance = color => {
      ctx.fillStyle = color
      ctx.fillRect(0, 0, 1, 1)
      const [r, g, b] = Array.from(ctx.getImageData(0, 0, 1, 1).data, v => {
        const t = v / 255
        return t <= 0.04045 ? t / 12.92 : ((t + 0.055) / 1.055) ** 2.4
      })
      return 0.2126 * r + 0.7152 * g + 0.0722 * b
    }
    const ratio = (a, b) => {
      const x = luminance(css.getPropertyValue(a))
      const y = luminance(css.getPropertyValue(b))
      return (Math.max(x, y) + 0.05) / (Math.min(x, y) + 0.05)
    }
    const artwork = [getComputedStyle(find('.ap-stage'), '::before')]
    if (!small) artwork.push(getComputedStyle(find('.dl-vignette')))
    else if (!document.querySelector('[data-disk-level]')) {
      const strip = getComputedStyle(find('.ap-topbar-left'), '::after')
      if (root.dataset.dashboardLook && !(parseFloat(strip.width) > 0)) throw new Error('No room for the phone picture')
      artwork.push(strip)
    }
    if (root.dataset.dashboardLook) {
      for (const style of artwork) {
        const url = style.backgroundImage.match(/^url\("(.+)"\)$/)?.[1]
        if (!url) throw new Error('The theme has no illustration')
        const img = new Image()
        img.src = url
        await img.decode()
        if (style.display === 'none' || parseFloat(style.height) <= 0) throw new Error('Hidden illustration')
      }
    }
    return {
      scheme: css.colorScheme, background: getComputedStyle(header).backgroundColor,
      palette: css.getPropertyValue('--bg-0'), selected: root.dataset.dashboardLook ?? null,
      lightSurface: luminance(css.getPropertyValue('--bg-0')) > luminance(css.getPropertyValue('--fg-1')),
      bodyContrast: ratio('--fg-1', '--bg-0'), actionContrast: ratio('--cta-fg', '--cta-bg'),
      messageContrast: ratio('--fg-3', '--bg-2'),
      animations: artwork.map(style => style.animationName),
    }
  }, mobile)
}

// This view arrives after the theme was selected. No route, name, plug-in
// registration or theme script connects its shadow root to the dashboard.
export async function checkExtension(page, choose) {
  const extension = await page.evaluateHandle(() => {
    const mount = document.createElement('aside')
    mount.inert = true
    mount.style.cssText = 'position: fixed; right: 0; bottom: 0; pointer-events: none'
    const card = document.createElement('article')
    card.className = 'ap-card'
    const heading = document.createElement('h2')
    heading.className = 'ap-card-title'
    const action = document.createElement('button')
    action.className = 'btn-primary'
    card.append(heading, action)
    const host = document.createElement('section')
    const shadow = host.attachShadow({ mode: 'open' })
    const panel = document.createElement('article')
    panel.style.cssText = 'background-color: var(--bg-1); background-image: var(--look-panel, none); box-shadow: var(--look-shadow, none)'
    const title = document.createElement('h2')
    title.style.fontFamily = 'var(--look-heading, inherit)'
    title.textContent = 'Extension'
    const button = document.createElement('button')
    button.style.cssText = 'background: var(--cta-bg); color: var(--cta-fg)'
    panel.append(title, button)
    shadow.append(panel)
    mount.append(card, host)
    document.body.append(mount)
    return { mount, card, panel, title, heading, action, button }
  })
  try {
    const sample = async () => {
      await waitForColours(extension)
      return extension.evaluate(({ card, panel, title, heading, action, button }) => {
        const read = (node, label, control) => {
          const style = getComputedStyle(node)
          const paint = getComputedStyle(control)
          return { fill: style.backgroundColor, texture: style.backgroundImage,
            shadow: style.boxShadow, font: getComputedStyle(label).fontFamily,
            action: paint.backgroundColor, ink: paint.color }
        }
        return { selected: document.documentElement.dataset.dashboardLook ?? null,
          shared: read(card, heading, action), custom: read(panel, title, button) }
      })
    }
    const before = await sample()
    assert.deepEqual(before.custom, before.shared)
    assert.notEqual(before.custom.texture, 'none')
    const results = []
    const surfaces = new Set()
    for (const id of THEME_PRESETS) {
      await choose(id)
      const { selected, custom, shared } = await sample()
      const illustrated = isPictureTheme(id)
      assert.equal(selected, illustrated ? id : null)
      assert.deepEqual(custom, shared, 'Shadow root must inherit the ' + id + ' surface')
      assert.notEqual(custom.action, custom.ink)
      assert.notEqual(custom.action, 'rgba(0, 0, 0, 0)')
      if (illustrated) {
        assert.notEqual(custom.texture, 'none')
        surfaces.add(JSON.stringify([custom.fill, custom.texture, custom.shadow, custom.font]))
      } else {
        assert.equal(custom.texture, 'none')
        assert.equal(custom.shadow, 'none')
        if (id === 'dark') assert.notEqual(custom.fill, before.custom.fill)
      }
      results.push({ id, selected, custom, shared })
    }
    assert.equal(surfaces.size, PICTURE_THEMES.length, 'Each illustration must reach the mounted card')
    if (before.selected !== THEME_PRESETS.at(-1)) await choose(before.selected)
    assert.deepEqual(await sample(), before)
    return results
  } finally {
    await extension.evaluate(({ mount }) => mount.remove())
    await extension.dispose()
  }
}

export async function checkButton(button) {
  await waitForColours(button)
  const alpha = await button.evaluate(el => {
    const context = document.createElement('canvas').getContext('2d')
    context.fillStyle = getComputedStyle(el).backgroundColor
    context.fillRect(0, 0, 1, 1)
    return context.getImageData(0, 0, 1, 1).data[3]
  })
  assert.equal(alpha, 255, 'The illustration must not show through a button label')
}
