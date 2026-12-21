/**
 * Scroll a `.vlist` container so `index` is visible without stealing focus or
 * modifying `VirtualList`. Call only from explicit keyboard navigation handlers
 * so background refreshes and search typing never yank manual scroll position.
 */
export function scrollVlistIndexIntoView(
  vlist: HTMLElement | null | undefined,
  index: number,
  totalCount: number,
  estimateSize: number,
  fallbackViewportHeight = 400,
): void {
  if (!vlist || totalCount <= 0) return
  const clamped = Math.max(0, Math.min(totalCount - 1, Math.trunc(index)))
  if (clamped === 0) {
    vlist.scrollTop = 0
    return
  }
  const viewH = vlist.clientHeight > 0 ? vlist.clientHeight : fallbackViewportHeight
  const inner = vlist.firstElementChild instanceof HTMLElement ? vlist.firstElementChild : null
  const totalH = parseFloat(inner?.style.height ?? '') || vlist.scrollHeight || totalCount * estimateSize
  if (clamped >= totalCount - 1) {
    vlist.scrollTop = Math.max(0, totalH - viewH)
    return
  }
  const row = vlist.querySelector<HTMLElement>(`.vlist-row[data-index="${clamped}"]`)
  const translateMatch = row?.style.transform.match(/translateY\(\s*(-?[\d.]+)px\s*\)/)
  const rowTop = translateMatch ? parseFloat(translateMatch[1]!) : clamped * estimateSize
  const measuredH = row ? row.getBoundingClientRect().height : 0
  const rowH = measuredH > 0 ? measuredH : estimateSize
  const rowBottom = rowTop + rowH
  if (rowTop < vlist.scrollTop) {
    vlist.scrollTop = Math.max(0, rowTop)
  } else if (rowBottom > vlist.scrollTop + viewH) {
    vlist.scrollTop = Math.max(0, Math.min(totalH - viewH, rowBottom - viewH))
  }
}
