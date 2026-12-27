import assert from 'node:assert/strict'

// A computed animation name also exists when its keyframes never ran.
// Listen before the click so even a short entrance is observed in a busy tab.
export async function chooseWithMotion(page, choose, id) {
  const trace = await page.evaluateHandle(picture => {
    const ended = {}
    const observe = event => {
      if (document.documentElement.dataset.dashboardLook !== picture || event.elapsedTime <= 0) return
      if (event.target.matches('.ap-stage') && event.pseudoElement === '::before') ended.panorama = event.animationName
      if (event.target.matches('.dl-vignette') && !event.pseudoElement) ended.vignette = event.animationName
    }
    document.addEventListener('animationend', observe)
    return { ended, stop: () => document.removeEventListener('animationend', observe) }
  }, id)
  try {
    await choose(id)
    const complete = await page.waitForFunction(({ ended }) => Boolean(ended.panorama && ended.vignette),
      trace, { timeout: 10_000 })
    await complete.dispose()
    return await trace.evaluate(({ ended }) => [ended.panorama, ended.vignette])
  } finally {
    await trace.evaluate(({ stop }) => stop())
    await trace.dispose()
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
      const transitioning = nodes.some(node => node.getAnimations().some(effect =>
        effect instanceof CSSTransition && (effect.pending || effect.playState === 'running')))
      if (!transitioning) return
    } while (performance.now() < deadline)
    throw new Error('CSS transitions did not settle on ' + nodes.map(node => node.tagName + '.' + node.className))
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
export async function checkExtension(page, choose, pictures) {
  const extension = await page.evaluateHandle(() => {
    const mount = document.createElement('aside')
    mount.inert = true
    mount.style.cssText = 'position: fixed; right: 0; bottom: 0; pointer-events: none'
    const card = document.createElement('article')
    card.className = 'ap-card'
    const heading = document.createElement('h2')
    heading.className = 'ap-card-title'
    card.append(heading)
    const host = document.createElement('section')
    const shadow = host.attachShadow({ mode: 'open' })
    const panel = document.createElement('article')
    panel.style.cssText = 'background-color: var(--bg-1); background-image: var(--look-panel, none); box-shadow: var(--look-shadow, none)'
    const title = document.createElement('h2')
    title.style.fontFamily = 'var(--look-heading, inherit)'
    title.textContent = 'Extension'
    panel.append(title)
    shadow.append(panel)
    mount.append(card, host)
    document.body.append(mount)
    return { mount, card, panel, title, heading }
  })
  try {
    const sample = async () => {
      await waitForColours(extension)
      return extension.evaluate(({ card, panel, title, heading }) => {
        const read = (node, label) => {
          const style = getComputedStyle(node)
          return { fill: style.backgroundColor, texture: style.backgroundImage,
            shadow: style.boxShadow, font: getComputedStyle(label).fontFamily }
        }
        return { shared: read(card, heading), custom: read(panel, title) }
      })
    }
    const before = await sample()
    assert.deepEqual(before.custom, before.shared)
    assert.notEqual(before.custom.texture, 'none')
    await choose('dark')
    const plain = await sample()
    assert.equal(plain.custom.texture, 'none')
    assert.equal(plain.custom.shadow, 'none')
    assert.notEqual(plain.custom.fill, before.custom.fill)
    for (const picture of pictures) {
      await choose(picture)
      const { custom, shared } = await sample()
      assert.deepEqual(custom, shared, 'Shadow root must inherit the ' + picture + ' surface')
      assert.notEqual(custom.texture, 'none')
    }
    assert.deepEqual(await sample(), before)
  } finally {
    await extension.evaluate(({ mount }) => mount.remove())
    await extension.dispose()
  }
  console.info('Late-mounted shadow root and shared card follow the same themes', pictures)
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
