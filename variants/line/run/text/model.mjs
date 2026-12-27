// Facts of a drawing without a browser: the page is put together by the engine and laid out in the plainest way, one block below the other.
export const W = process.env.ENGINE ?? new URL('../src/', import.meta.url).href
const { compose } = await import(W + 'compose.ts'), { pageOf, nodesOf, isElement, isText, attributeOf } = await import(W + 'tree.ts')
export const { edit } = await import(W + 'nodes.ts')
export const { differ, inFrame } = await import(W + 'difference/differ.ts'), { told } = await import(W + 'difference/told.ts'), { paired } = await import(W + 'difference/laid.ts')
const MARK = 'data-design-mark', OF = 'data-design-of', OURS = 'data-design-'
const LINE = 20, LETTER = 8, INLINE = new Set(['b', 'i', 'em', 'span', 'a', 'small', 'strong', 'u'])
const base = (words, tag) => ({ ...(words ? { 'color': '#222222', 'font-family': 'sans-serif', 'font-size': '16px' } : {}), ...(INLINE.has(tag) ? { display: 'inline' } : {}) })
/** `wear(tag, attributes)` gives more of its style, and `rules` those of the sheet with a test for the elements that they apply to. */
export function facts(html, { parts = {}, width = 390, wear = () => ({}), rules = [], names = {}, long } = {}) {
  const { drawn, parts: { built } } = compose({ html, lang: 'en', css: '', parts: Object.entries(parts).map(([name, html]) => ({ name, html })), assets: new Map() }), page = pageOf(drawn)
  const nodes = [], looks = {}, dresses = [], lined = {}, firsts = new Set(), root = page.childNodes.find(n => n.tagName === 'html'), body = root.childNodes.find(n => n.tagName === 'body')
  const dress = one => { const key = JSON.stringify(one), at = dresses.findIndex(d => JSON.stringify(d) === key); return at >= 0 ? at : dresses.push(one) - 1 }
  const lay = (e, x, y, w, within, above = [], off = false) => {
    const mark = attributeOf(e, MARK), attrs = Object.fromEntries(e.attrs.filter(a => !a.name.startsWith(OURS)).map(a => [a.name, a.value]))
    const own = e.childNodes.filter(isText).map(t => t.value).join(' ').replace(/\s+/g, ' ').trim(), more = wear(e.tagName, attrs, above), pad = parseFloat(more.padding ?? 0), { padding: _, ...style } = more, gone = off || more.display === 'none'
    let h = pad, rows = 0
    if (own) { rows = Math.ceil((own.length * LETTER) / (w - 2 * pad)); h += rows * LINE }
    const at = nodes.length
    if (mark) { nodes.push(undefined); if (!(mark in looks)) { looks[mark] = null; firsts.add(e) } }
    for (const c of e.childNodes) if (isElement(c) && !['style', 'script', 'template'].includes(c.tagName)) h += lay(c, x + pad, y + h, w - 2 * pad, mark ?? within, [attrs, ...above], gone)
    h += pad
    if (mark) {
      const drawnOne = h > 0 && !gone, n = { mark, tag: e.tagName, within: mark === within ? undefined : within, x, y, w, h, words: own.slice(0, 200), rows, size: 16, weight: 400, family: 'sans-serif', ink: '#222222', shows: attrs.alt }
      nodes[at] = drawnOne ? n : null
      if (firsts.has(e)) looks[mark] = { dress: dress({ style: { ...base(own, e.tagName), ...style }, rules: rules.flatMap((r, i) => (r.for(e.tagName, attrs, above) ? [i] : [])) }), attributes: attrs, ...(attributeOf(e, OF) && attributeOf(e, 'data-design-given') ? { of: attributeOf(e, OF).split(' '), given: JSON.parse(attributeOf(e, 'data-design-given')) } : {}), ...(own.length > 200 ? { words: own } : {}), ...(own ? { line: [x, x + Math.min(w, own.length * LETTER), y + pad + 15] } : {}), ...(drawnOne ? {} : { bare: { tag: e.tagName, within, words: own.slice(0, 200) } }) }
      else if (looks[mark]?.bare) looks[mark].bare.words = `${looks[mark].bare.words} ${own.slice(0, 200)}`.trim()
      if (own && drawnOne && !lined[mark]) lined[mark] = { align: 'start', vertical: false, chars: Array.from({ length: rows }, () => 10), x: x + pad, right: x + pad + Math.min(w - 2 * pad, own.length * LETTER) }
    }
    return gone ? 0 : h
  }
  looks.html = { dress: dress({ style: {}, rules: [] }), attributes: {} }; looks.body = { dress: dress({ style: {}, rules: rules.flatMap((r, i) => (r.for('body', {}) ? [i] : [])) }), attributes: {} }
  const high = lay(body, 0, 0, width), placed = []
  // One mark for several elements is one thing, as in nodes.ts.
  for (const n of nodes) { if (!n) continue; const first = placed.find(p => p.mark === n.mark); if (!first) { placed.push({ ...n }); continue } const y = Math.min(first.y, n.y); Object.assign(first, { h: Math.max(first.y + first.h, n.y + n.h) - y, y, words: `${first.words} ${n.words}`.trim(), rows: first.rows + n.rows }) }
  const h = long ?? Math.max(844, high), columns = Math.ceil(width / 32), tiles = new Uint32Array(columns * Math.ceil(h / 32)).fill(1)
  // Every tile is painted with the words that lie on it, so that it is another one when they are.
  for (const n of placed) if (n.words) for (let row = Math.floor(n.y / 32); row <= Math.floor((n.y + n.h - 1) / 32); row++) for (let c = 0; c < columns; c++) { let k = tiles[row * columns + c]; for (const l of `${n.words}${n.y}`) k = Math.imul(k ^ l.charCodeAt(0), 16777619); tiles[row * columns + c] = k >>> 0 }
  return JSON.parse(JSON.stringify({ frame: String(width), width, height: h, long: h, names, nodes: placed, worn: { rules: rules.map(({ for: _, ...r }) => ({ when: '', on: true, of: 'sheet', ...r })), dresses, looks }, built, lined, prints: { columns, tiles: Buffer.from(tiles.buffer).toString('base64') } }))
}
/** An edit from its words to the parts of the answer. */
export function answer(html, edits, options = {}, after = options) {
  const parts = options.parts ?? {}, done = edit(html, Object.entries(parts).map(([name, text]) => ({ name, text })), edits)
  if (!done.ok) return { refused: done.why }
  const next = Object.fromEntries(done.value.parts.map(p => [p.name, p.text])), before = facts(html, options), is = facts(done.value.sheet, { ...after, parts: { ...parts, ...next } })
  const { changes, same } = differ([before], [is], done.value.marks)
  return { edited: done.value.edited, marks: done.value.marks, before, after: is, changes, same, ...told(done.value.edited, changes) }
}
export function show(name, a) {
  console.log(`== ${name}`)
  if (a.refused) return console.log('   refused:', a.refused)
  if (a.edited) console.log(`   edited ${a.edited.join(' ')}`)
  for (const [title, all] of [['asked', a.asked], ['so', a.followed], ['NOT ASKED FOR', a.unasked]]) for (const c of all ?? []) console.log(`   ${title}: ${c.say}   [${c.key} <- ${c.because.join(', ')}]`)
  for (const s of a.same ?? []) if (s) console.log(`   same: ${s}`)
}
