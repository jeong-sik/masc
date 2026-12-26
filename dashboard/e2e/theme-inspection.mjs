import assert from 'node:assert/strict'

export async function inspect(page, mobile) {
  return page.evaluate(async small => {
    const root = document.documentElement
    const css = getComputedStyle(root)
    const find = selector => {
      const el = document.querySelector(selector)
      if (!el) throw new Error('Missing ' + selector)
      return el
    }
    // Reduced motion still gives every element a short CSS transition. Wait
    // for the actual background change before sampling the resulting colour.
    const header = find('.ap-topbar')
    await Promise.all(header.getAnimations()
      .filter(effect => effect instanceof CSSTransition && effect.transitionProperty === 'background-color')
      .map(effect => effect.finished))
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
    const sample = () => extension.evaluate(async ({ card, panel, title, heading }) => {
      await Promise.all([card, panel, title, heading].flatMap(el => el.getAnimations())
        .filter(animation => animation instanceof CSSTransition)
        .map(animation => animation.finished))
      const read = (node, label) => {
        const style = getComputedStyle(node)
        return { fill: style.backgroundColor, texture: style.backgroundImage,
          shadow: style.boxShadow, font: getComputedStyle(label).fontFamily }
      }
      return { shared: read(card, heading), custom: read(panel, title) }
    })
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
  const alpha = await button.evaluate(async el => {
    await Promise.all(el.getAnimations().filter(animation => animation instanceof CSSTransition)
      .map(animation => animation.finished))
    const context = document.createElement('canvas').getContext('2d')
    context.fillStyle = getComputedStyle(el).backgroundColor
    context.fillRect(0, 0, 1, 1)
    return context.getImageData(0, 0, 1, 1).data[3]
  })
  assert.equal(alpha, 255, 'The illustration must not show through a button label')
}
