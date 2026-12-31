/** What is drawn to an edge of the stage scrolls it on, for as long as it is held there, and stays under the pointer. */

/** In CSS pixels: so fast a second, and so far beyond the edge it is that fast. */
const FASTEST = 720
const FASTEST_AT = 24
/** An element can be larger than the stage. So the pointer alone counts, from here to the edge. */
const NEAR = 40

export interface Pointer { readonly clientX: number; readonly clientY: number }

export type Axis = 'x' | 'y'

export interface Edges {
  readonly stage: HTMLElement
  /** What of the stage is in sight. */
  readonly area: DOMRect
  /** The page that it is on. */
  readonly page: Element | null
  /** Nothing scrolls while the pointer is in here. */
  readonly calm: DOMRect
}

/** The stage around something on it. One without a size shows nothing that could scroll. */
export function sightOf(thing: Element): Omit<Edges, 'calm'> | null {
  const stage = thing.closest<HTMLElement>('.db-stage')
  if (!stage) return null
  const bounds = stage.getBoundingClientRect()
  const area = new DOMRect(bounds.left + stage.clientLeft, bounds.top + stage.clientTop,
    stage.clientWidth, stage.clientHeight)
  return area.width && area.height ? { stage, area, page: thing.closest('.db-sheet') } : null
}

/** Where an element was pressed near an edge, nothing scrolls until the pointer goes on from there. */
export function edgesFrom(thing: Element, { clientX, clientY }: Pointer): Edges | null {
  const sight = sightOf(thing)
  if (sight === null) return null
  const { area } = sight
  const left = Math.min(area.left + NEAR, clientX), right = Math.max(area.right - NEAR, clientX)
  const top = Math.min(area.top + NEAR, clientY), bottom = Math.max(area.bottom - NEAR, clientY)
  return { ...sight, calm: new DOMRect(left, top, right - left, bottom - top) }
}

export interface Pull {
  /** The pointer has moved. */
  moved(): void
  end(): void
}

/** `follow` brings what is carried back under the pointer, whatever scrolled the page away from there. */
export function openPull({ stage, area, page, calm }: Edges, { pointer, isAtEnd, follow }: {
  pointer: () => Pointer
  /** Whether it can go no further on the page. `way` is 1 to the right and down, and -1 back. */
  isAtEnd: (axis: Axis, way: number) => boolean
  follow: () => void
}): Pull {
  let frame: number | null = null
  const beyond = (axis: Axis, at: number, start: number, end: number) => {
    const past = at - Math.max(start, Math.min(at, end))
    return past !== 0 && isAtEnd(axis, Math.sign(past)) ? 0 : past
  }
  /** Whether the page goes on beyond that edge. */
  const goesOn = (way: number) => {
    const box = page?.getBoundingClientRect()
    return box !== undefined && (way < 0 ? box.left < area.left - 1 : box.right > area.right + 1)
  }
  const begin = () => {
    let last: number | undefined, x = 0, y = 0
    const step = (now: number) => {
      frame = null
      const { clientX, clientY } = pointer()
      // Leave horizontal swiping between drafts to the person. Where the
      // stage goes every way, it goes on for as long as the page does.
      let vx = stage.hasAttribute('data-free') ? beyond('x', clientX, calm.left, calm.right) : 0
      if (vx && !goesOn(vx)) vx = 0
      let vy = beyond('y', clientY, calm.top, calm.bottom)
      // Sizes are whole CSS pixels but scroll offsets can be fractional.
      // A blocked axis must not stop slow movement along the other one.
      const beforeX = stage.scrollLeft, beforeY = stage.scrollTop
      if (vx < 0 ? beforeX < 1 : vx > 0 && stage.scrollWidth - area.width - beforeX < 1) vx = 0
      if (vy < 0 ? beforeY < 1 : vy > 0 && stage.scrollHeight - area.height - beforeY < 1) vy = 0
      if (!vx && !vy) return
      // The same speed is reached when scrolling diagonally.
      const rate = FASTEST / Math.max(FASTEST_AT, Math.hypot(vx, vy))
      // Carry fractions on high refresh displays. Don't make up lost time
      // in a single jump after a long frame or a suspended tab.
      const seconds = Math.min(50, now - (last ?? now)) / 1000
      last = now
      x = vx ? x + vx * rate * seconds : 0
      y = vy ? y + vy * rate * seconds : 0
      const left = Math.trunc(x), top = Math.trunc(y)
      if (left || top) {
        x -= left
        y -= top
        stage.scrollBy({ left, top, behavior: 'instant' })
        if (stage.scrollLeft === beforeX && stage.scrollTop === beforeY) return
        follow()
      }
      frame = requestAnimationFrame(step)
    }
    frame = requestAnimationFrame(step)
  }
  // A wheel can scroll it, too.
  stage.addEventListener('scroll', follow)
  return {
    moved() {
      const { clientX, clientY } = pointer()
      const isCalm = clientX >= calm.left && clientX <= calm.right && clientY >= calm.top && clientY <= calm.bottom
      if (frame === null && !isCalm) begin()
    },
    end() {
      if (frame !== null) cancelAnimationFrame(frame)
      frame = null
      stage.removeEventListener('scroll', follow)
    },
  }
}
