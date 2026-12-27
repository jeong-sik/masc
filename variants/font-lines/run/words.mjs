// What a page shows of its words, for the browser: every text in the order of the page, with how wide its letters are together
// however they break into lines, into how many lines they do, where the first of them stands, and in which font of the page.
export const words = page => page.evaluate(() => {
  const bare = name => name.trim().replace(/^["']|["']$/g, '').toLowerCase(), WEIGHTS = { normal: 400, bold: 700 }
  const fonts = [...document.fonts].filter(font => font.status !== 'error').map(font => ({ family: bare(font.family), weights: font.weight.split(' ').map(one => WEIGHTS[one] ?? Number(one)), leans: font.style !== 'normal' }))
  /** How CSS puts the weights of a family in order, the one that is worn first: www.w3.org/TR/css-fonts-4/#font-style-matching */
  const far = ([least, most = least], wanted) => {
    if (wanted >= least && wanted <= most) return 0
    const isHeavier = least > wanted, by = isHeavier ? least - wanted : wanted - most
    if (wanted >= 400 && wanted <= 500) return by + (isHeavier ? (least <= 500 ? 0 : 2000) : 1000)
    return by + (isHeavier === wanted > 500 ? 0 : 1000)
  }
  /** The first family of its list that the page has, in the weight that is drawn, which can be another one than is asked for. */
  const fontOf = style => {
    const family = style.fontFamily.split(',').map(bare).find(name => fonts.some(font => font.family === name))
    if (family === undefined) return 'a font of the machine'
    const wanted = Number(style.fontWeight), mine = fonts.filter(font => font.family === family), leaning = mine.filter(font => font.leans === (style.fontStyle !== 'normal'))
    const { weights: [least, most = least], leans } = (leaning.length ? leaning : mine).reduce((a, b) => (far(b.weights, wanted) < far(a.weights, wanted) ? b : a))
    return `${family} ${Math.min(Math.max(wanted, least), most)}${leans ? ' italic' : ''}`
  }
  /** The node that holds a place in all of these texts together, and the place in that one. */
  const placeIn = (nodes, at) => {
    const node = nodes.find(({ data }) => { if (at <= data.length) return true; at -= data.length; return false })
    return [node, at]
  }
  const walk = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT), found = [], range = document.createRange()
  while (walk.nextNode()) {
    const first = walk.currentNode, nodes = [first]
    // What a framework writes as several texts beside each other is one text in a page that was saved.
    for (let next = first.nextSibling; next?.nodeType === Node.TEXT_NODE || next?.nodeType === Node.COMMENT_NODE; next = next.nextSibling) if (next.nodeType === Node.TEXT_NODE) nodes.push(walk.currentNode = next)
    const data = nodes.map(node => node.data).join(''), text = data.replace(/\s+/g, ' ').trim()
    if (!text || first.parentElement.closest('style,script,noscript,template')) continue
    // From its first letter to its last. A space before or after them is as wide as a space, but has no width where the line breaks at it.
    range.setStart(...placeIn(nodes, data.search(/[^ \t\n\r\f]/)))
    range.setEnd(...placeIn(nodes, data.replace(/[ \t\n\r\f]+$/, '').length))
    const boxes = [...range.getClientRects()].filter(box => box.width > 0), style = getComputedStyle(first.parentElement)
    if (!boxes.length || style.visibility !== 'visible') continue
    found.push({
      text, width: boxes.reduce((sum, box) => sum + box.width, 0), lines: new Set(boxes.map(box => Math.round(box.top))).size,
      x: boxes[0].x + scrollX, y: boxes[0].y + scrollY, tall: boxes[0].height, family: style.fontFamily, weight: style.fontWeight, size: style.fontSize, font: fontOf(style),
    })
  }
  return found
})
