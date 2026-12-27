(async () => {
  // Saves the page as it stands now as one file that runs nothing, for design_import with "from": "page".
  // All of it is one expression, for the `source` of an `evaluate` step. It sends nothing to anybody.
  let room = 400000 // letters for pictures; with 0 all of them stay behind
  const left = new Map(), moves = [], live = document.documentElement
  const leave = what => left.set(what, (left.get(what) ?? 0) + 1)
  // Out of what the browser keeps. Of what it does not keep this fails, and asks nobody.
  const kept = async (address, base) => (await fetch(new URL(address, base), { mode: 'same-origin', cache: 'only-if-cached' })).blob()
  const fill = async (css, base) => {
    for (const [named, ...ways] of css.matchAll(/url\((?:"([^"]+)"|'([^']+)'|([^"')\s]+))\)/g)) {
      const address = ways.find(Boolean)
      if (/^(data:|#)/.test(address)) continue
      const data = await kept(address, base).then(file => new Promise(done => Object.assign(new FileReader(), { onload() { done(this.result) } }).readAsDataURL(file))).catch(() => '')
      const fits = data && data.length < room
      if (fits) room -= data.length
      else leave('a picture that a style names, of another origin, no longer kept or too large')
      css = css.replace(named, `url("${fits ? data : 'data:,'}")`)
    }
    return css
  }

  // In a document of its own nothing is loaded, and no element of the app comes to life.
  const page = document.implementation.createHTMLDocument().importNode(live, true), copies = page.querySelectorAll('*')
  live.querySelectorAll('*').forEach((from, i) => {
    const to = copies[i], tag = from.localName
    if (from.shadowRoot || /^(iframe|object|embed|video)$/.test(tag)) leave(`what ${from.shadowRoot ? 'the shadow root of ' : ''}${tag} draws`)
    if (tag === 'option') to.toggleAttribute('selected', from.selected)
    else if (/^(hidden|file)$/.test(from.type)) to.removeAttribute('value')
    else if (tag === 'input' && /^(checkbox|radio)$/.test(from.type)) to.toggleAttribute('checked', from.checked)
    else if (tag === 'input' || tag === 'textarea') {
      const isSecret = from.value && /passw|passc|pwd|\bpin|secret|token|otp|one-time|\bcc-|cv[cv]/i.test([from.type, from.autocomplete, from.name, from.id])
      if (isSecret) leave('what is typed into a secret field')
      const typed = isSecret ? '********' : from.value
      if (tag === 'textarea') to.textContent = typed
      else if (typed !== (to.getAttribute('value') ?? '')) to.setAttribute('value', typed)
    } else if (tag === 'img' || tag === 'canvas') {
      // No larger than it is seen. The density keeps the size that the page reckons with.
      const wide = from.naturalWidth || from.width, high = from.naturalHeight || from.height
      const share = Math.min(1, Math.max(from.clientWidth / wide, from.clientHeight / high))
      const paper = Object.assign(document.createElement('canvas'), { width: Math.ceil(wide * share), height: Math.ceil(high * share) })
      let address = '', density = 1
      if (share > 0 && (tag === 'canvas' || from.naturalWidth)) try {
        paper.getContext('2d').drawImage(from, 0, 0, paper.width, paper.height)
        address = paper.toDataURL('image/webp', tag === 'canvas' || paper.width * paper.height < 40000 ? 1 : 0.8)
      } catch {} // One of another origin cannot be read.
      if (address && address.length < room) {
        room -= address.length
        density = paper.width / wide
      } else {
        leave('a picture of another origin, out of sight or too large, with a grey field in its place')
        address = 'data:image/svg+xml,' + encodeURIComponent(`<svg xmlns="http://www.w3.org/2000/svg" width="${wide}" height="${high}"><rect width="100%" height="100%" fill="gray"/></svg>`)
      }
      if (tag === 'canvas') {
        const style = getComputedStyle(from)
        to.replaceChildren()
        // Without scripts a browser draws a canvas as plain inline fallback, not as a box of its own size.
        Object.assign(to.style, {
          ...(from.getClientRects().length ? { ...(style.display === 'inline' ? { display: 'inline-block' } : {}), width: style.width, height: style.height } : {}),
          backgroundImage: `url("${address}")`, backgroundPosition: '0 0', backgroundSize: '100% 100%', backgroundOrigin: 'content-box', backgroundRepeat: 'no-repeat'
        })
      }
      else {
        for (const name of ['src', 'sizes', 'loading']) to.removeAttribute(name)
        to.setAttribute('srcset', `${address} ${density}x`)
      }
    }
    if (from.matches(':modal,:popover-open')) {
      // The browser lays these over all else. No markup says so, so rules have to.
      const under = getComputedStyle(from, '::backdrop'), behind = document.createElement('div')
      behind.style.cssText = `all:initial;position:fixed;inset:0;z-index:2147483647;background:${under.background};backdrop-filter:${under.backdropFilter};opacity:${under.opacity}`
      to.before(behind)
      to.setAttribute('data-top-layer', '')
    }
  })
  for (const one of page.querySelectorAll('script,noscript,template,style,link,base,source,meta:not([name=viewport],[name=color-scheme])')) one.remove()

  // Whether anything that stands on the page can wear a rule, be it when it is hovered or has the focus.
  const isWorn = selector => {
    const plain = selector.replace(/\[[^\]]*\]|\\[^]|::?[\w-]+(\(([^()]|\([^()]*\))*\))?/g, piece => piece[0] === ':' ? '' : piece)
    try { return document.querySelector(plain) !== null } catch { return true }
  }
  // Of a shorthand with var() that a later line changes, the browser gives nothing back. The text of the sheet has it.
  const isGone = lines => /(^|; )(?!--)[\w-]+: ( !important)?;/.test(lines)
  // Where there is no text, what the first that wears the rule has now stands for it.
  const asWorn = (lines, selector = '') => {
    const [, plain, part] = /^([^]*?)(::[\w-]+)?$/.exec(selector)
    let wearer
    try { wearer = document.querySelector(plain) } catch {}
    leave(wearer ? 'a name in a style sheet, with its value of now in its place' : 'a line of a style sheet that the browser does not give back')
    return lines.replace(/(?<=^|; )(?!--)([\w-]+)(: )(?=( !important)?;)/g, (_, name, is) => wearer ? name + is + getComputedStyle(wearer, part).getPropertyValue(name) : '')
  }
  const within = (rule, css) => rule && css ? `${rule}{${css}}\n` : css
  const write = (rule, said, isNested) => {
    const text = rule.cssText, head = text.split('{')[0], inside = isNested => [...rule.cssRules].map(one => write(one, said, isNested)).join('')
    if (head[0] !== '@') {
      // Two rules can look the same without their names, so each takes its lines out in the order of the text, also when nobody wears it.
      const lines = rule.style.cssText, first = isGone(lines) && said.get(lines)?.shift()
      if (!isNested && rule.selectorText && !isWorn(rule.selectorText)) return ''
      const own = isGone(lines) ? first ?? asWorn(lines, isNested ? '' : rule.selectorText) : lines
      return rule.selectorText ? `${rule.selectorText}{${own};${inside(true)}}\n` : `${own};`
    }
    if (/^@font-face/.test(head)) return ''
    if (/^@(-webkit-)?keyframes/.test(head)) { moves.push([rule.name, text]); return '' }
    if (!rule.cssRules || /^@page/.test(head)) return text
    // An empty layer still has its place in the order of layers.
    return within(head, inside(isNested) || (/^@layer/.test(head) ? ' ' : ''))
  }
  const read = async sheet => {
    let css = '', rules
    try { rules = [...sheet.cssRules] } catch { leave(`the style sheet ${sheet.href.replace(/\?.*/, '')}, which no script may read`); return '' }
    const said = new Map(), plain = document.createElement('i').style, base = sheet.href ?? document.baseURI
    const text = sheet.href ? await kept(base).then(file => file.text(), () => '') : sheet.ownerNode?.textContent ?? ''
    for (const piece of text.replace(/\/\*[^]*?\*\//g, '').match(/[^{}]+[{}]/g) ?? []) {
      // Before a brace that opens stands the beginning of the next rule.
      const lines = piece.slice(0, piece.at(-1) === '{' ? piece.lastIndexOf(';') + 1 : -1)
      plain.cssText = lines
      if (isGone(plain.cssText)) said.set(plain.cssText, [...said.get(plain.cssText) ?? [], lines])
    }
    for (const rule of rules) {
      const { styleSheet, media, supportsText, layerName } = rule
      if (!(rule instanceof CSSImportRule)) css += await fill(write(rule, said), base)
      else css += within(media.mediaText && `@media ${media.mediaText}`, within(supportsText && `@supports (${supportsText})`, within(layerName !== null && `@layer ${layerName}`, styleSheet ? await read(styleSheet) : '')))
    }
    return css
  }
  let css = ''
  for (const sheet of [...document.styleSheets, ...document.adoptedStyleSheets]) if (!sheet.disabled) css += within(sheet.media.mediaText && `@media ${sheet.media.mediaText}`, await read(sheet))
  css += moves.filter(([name]) => css.includes(name)).map(([, text]) => text).join('\n')
  if (page.querySelector('[data-top-layer]')) css = `@layer{[data-top-layer]{display:block;z-index:2147483647!important}dialog[data-top-layer]{position:fixed;inset-block:0;overflow:auto;max-width:calc(100% - 6px - 2em);max-height:calc(100% - 6px - 2em)}}\n${css}`
  // What nobody sees can be a key, or tell of somebody: attributes that a framework made up, unless a rule asks for them, and comments.
  const asked = new Set([...css.toLowerCase().matchAll(/(?:(?<!\\)\[|attr\()\s*((?:\\.|[^\s=~|^$*[\]),\\])+)/g)].map(([, name]) => name.replace(/\\/g, '')))
  const isMadeUp = (one, name) => /^data-/.test(name) || one instanceof HTMLElement && /[-:@.]/.test(name) && !/^aria-/.test(name)
  for (const one of [page, ...page.querySelectorAll('*')]) for (const { name, value } of [...one.attributes]) {
    if (/^(on|srcdoc$)/.test(name) || isMadeUp(one, name) && !asked.has(name)) one.removeAttribute(name)
    // So can what stands in an address behind a question mark.
    else if (/^(href|src|data|action|formaction|poster|ping|cite)$/.test(name) && !/^data:/.test(value)) one.setAttribute(name, value.replace(/\?[^]*/, ''))
  }
  const walk = document.createTreeWalker(page, NodeFilter.SHOW_COMMENT), notes = []
  while (walk.nextNode()) notes.push(walk.currentNode)
  for (const note of notes) note.remove()
  const style = document.createElement('style')
  style.textContent = css.replace(/(?<!\\):(modal|popover-open)\b/g, '[data-top-layer]').replace(/<(?=\/style)/gi, '\\3c ')
  page.querySelector('head').append(Object.assign(document.createElement('meta'), { httpEquiv: 'content-type', content: 'text/html; charset=utf-8' }), style)
  for (const one of page.querySelectorAll('[style*="url("]')) one.style.cssText = await fill(one.style.cssText, document.baseURI)

  for (const { status, family } of document.fonts) if (status === 'loaded') leave(`a font file of ${family}`)
  const seen = `${location.origin}${location.pathname}${location.hash.replace(/[?=].*/, '')} at ${innerWidth}x${innerHeight}`
  const about = `Taken from ${seen}. Left out: ${[...left].map(([what, times]) => times > 1 ? `${times}x ${what}` : what).join('; ') || 'nothing'}.`
  const file = new Blob([document.compatMode === 'CSS1Compat' ? '<!doctype html>\n' : '', `<!-- ${about.replace(/-(?=-)/g, '- ')} -->\n${page.outerHTML}`], { type: 'text/html' })
  Object.assign(document.createElement('a'), { href: URL.createObjectURL(file), download: `page-${innerWidth}.html` }).click()
  return { bytes: file.size, about, people: 'What the page says of people is in the file, also where it is folded away. Do not import such a page as it is: have it shown with test data, and take it again.' }
})()
