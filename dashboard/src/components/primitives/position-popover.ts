/**
 * Keep a menu inside the visible viewport even when its toolbar wraps or sits
 * in a scrolling pane. The top layer preserves DOM order and inherited styles.
 */
export function positionPopover(trigger: HTMLElement, panel: HTMLElement, align: 'left' | 'right') {
  if (panel.isConnected && typeof panel.showPopover === 'function') {
    panel.popover = 'manual'
    panel.showPopover()
  }

  const viewport = window.visualViewport
  const gutter = 8
  const gap = 4
  const place = () => {
    const anchor = trigger.getBoundingClientRect()
    const x = viewport?.offsetLeft ?? 0
    const y = viewport?.offsetTop ?? 0
    const width = viewport?.width ?? document.documentElement.clientWidth
    const height = viewport?.height ?? document.documentElement.clientHeight
    const left = x + gutter
    const right = x + width - gutter
    const top = y + gutter
    const bottom = y + height - gutter
    panel.style.setProperty('--pm-width', `${Math.max(0, right - left)}px`)
    const panelWidth = panel.getBoundingClientRect().width
    const start = align === 'right' ? anchor.right - panelWidth : anchor.left
    panel.style.left = `${Math.max(left, Math.min(start, right - panelWidth))}px`

    const below = Math.max(top, anchor.bottom + gap)
    const above = Math.min(bottom, anchor.top - gap)
    const down = bottom - below
    const up = above - top
    const flip = up > down && panel.scrollHeight > down
    panel.style.setProperty('--pm-height', `${Math.max(0, flip ? up : down)}px`)
    panel.style.top = `${flip ? above - panel.getBoundingClientRect().height : below}px`
  }

  const onScroll = (event: Event) => {
    if (!(event.target instanceof Node && panel.contains(event.target))) place()
  }
  place()
  const observer = typeof ResizeObserver !== 'undefined' ? new ResizeObserver(place) : null
  // A sidebar can move a wrapped toolbar without resizing the button itself.
  for (let node: HTMLElement | null = trigger; node; node = node.parentElement) {
    observer?.observe(node)
  }
  observer?.observe(panel)
  document.addEventListener('scroll', onScroll, true)
  window.addEventListener('resize', place)
  viewport?.addEventListener('resize', place)
  viewport?.addEventListener('scroll', place)
  return () => {
    observer?.disconnect()
    document.removeEventListener('scroll', onScroll, true)
    window.removeEventListener('resize', place)
    viewport?.removeEventListener('resize', place)
    viewport?.removeEventListener('scroll', place)
    if (panel.isConnected && panel.popover === 'manual') panel.hidePopover()
  }
}
