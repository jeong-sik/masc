// What a page shows of its words, for the browser: every text in the order of the page, with how wide its letters are together
// however they break into lines, into how many lines they do, and where the first of them stands.
export const words = page => page.evaluate(() => {
  const walk = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT), found = [], range = document.createRange()
  while (walk.nextNode()) {
    const node = walk.currentNode, text = node.data.replace(/\s+/g, ' ').trim()
    if (!text || node.parentElement.closest('style,script,noscript,template')) continue
    range.selectNodeContents(node)
    const boxes = [...range.getClientRects()].filter(box => box.width > 0), style = getComputedStyle(node.parentElement)
    if (!boxes.length || style.visibility !== 'visible') continue
    found.push({
      text, width: boxes.reduce((sum, box) => sum + box.width, 0), lines: new Set(boxes.map(box => Math.round(box.top))).size,
      x: boxes[0].x + scrollX, y: boxes[0].y + scrollY, tall: boxes[0].height, family: style.fontFamily, weight: style.fontWeight, size: style.fontSize,
    })
  }
  return found
})
