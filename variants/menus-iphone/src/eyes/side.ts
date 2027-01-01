// The side of its screen where a page begins. One that is written from the
// right begins at the right side and goes on to the left, and so does one of
// upright lines that follow each other to the left. The functions run in the page.

export function goesLeft(): boolean {
  const { direction, writingMode } = getComputedStyle(document.body)
  return writingMode === 'horizontal-tb' ? direction === 'rtl' : writingMode.endsWith('-rl')
}

/**
 * Chromium moves a picture by how far the page goes on to the left of its
 * screen. It can take that from a layout one pixel wide, which it makes before
 * every picture and where nearly all of a page sticks out. (CaptureScreenshotImpl
 * in page_handler.cc, ApplyViewportOverride in dev_tools_emulator.cc.) With a
 * box this far out the page goes on by the same in every layout.
 */
export const FAR = 100_000

/** Puts that box there, and tells how far to the left the page goes on then: nowhere, if it begins at its left side. */
export function holdLeft(far: number): number {
  if (!goesLeft()) return 0
  const root = document.documentElement, box = root.appendChild(document.createElement('i'))
  box.style.cssText = `all: initial !important; position: absolute !important; left: ${-far}px !important; top: 0 !important; width: 1px !important; height: 1px !important`
  if (root.scrollWidth > far) return far
  box.remove()
  return 0
}
holdLeft.uses = [goesLeft]

/** Takes it away. No element of the page stands there: what is written after the body becomes a part of the body. */
export function letGo(): void {
  document.querySelector('html > i')!.remove()
}
