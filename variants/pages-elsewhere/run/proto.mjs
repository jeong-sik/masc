// Two ways to put the pages of a design into one file that is pressed through without a script. Drafts, to be held against the
// pages themselves in three browsers.
//   scoped  all pages in one document, each in an element of its own; the styles of one page go into @scope
//   framed  each page as it is in a frame of its own, <iframe srcdoc>, and the links move the document around them
import { attributeOf, bodyOf, element, isElement, isText, nodesOf, pageOf, text, written } from './tree.mjs'

export const SEALED = "default-src 'none'; style-src 'unsafe-inline'; img-src data:; font-src data:; media-src data:; base-uri 'none'; form-action 'none'"
const SCREEN = 'ds-screen', VALID = 'ds-go-valid', INVALID = 'ds-go-invalid'
/** Of a form that lacks something the button is there, which the browser then holds back. Of one that is right the link is. */
const PAIR = `form:not(:valid) .${VALID}, form:valid .${INVALID} { display: none !important; }`
const idOf = page => `screen-${page}`
const GOAL = /^([a-z][a-z\d]*(?:-[a-z\d]+)*)\.html(?:\?[^#]*)?(?:#(.+))?$/

const set = (node, name, value) => { const found = node.attrs.find(a => a.name === name); if (found) found.value = value; else node.attrs.push({ name, value }) }
const elementsOf = root => [...nodesOf(root)].filter(isElement)
const cssOf = style => style.childNodes.map(c => c.value ?? '').join('')

/** Gives every list of selectors in a style sheet to `change`, with the declarations that follow it. Rules inside of rules stay as they are. */
export function changed(css, change) {
  let out = '', head = ''
  const skip = i => { // The end of a comment or a string that begins here.
    if (css.startsWith('/*', i)) { const end = css.indexOf('*/', i + 2); return end < 0 ? css.length : end + 2 }
    if (css[i] !== '"' && css[i] !== "'") return i
    for (let at = i + 1; at < css.length; at++) { if (css[at] === '\\') at++; else if (css[at] === css[i]) return at + 1 }
    return css.length
  }
  const closing = i => { let deep = 1; for (let at = i; at < css.length; at++) { const past = skip(at); if (past > at) { at = past - 1; continue } if (css[at] === '{') deep++; else if (css[at] === '}' && !--deep) return at } return css.length }
  for (let i = 0; i < css.length; i++) {
    const past = skip(i)
    if (past > i) { head += css.slice(i, past); i = past - 1; continue }
    const c = css[i]
    if (c === ';' || c === '}') { out += head + c; head = '' }
    else if (c !== '{') head += c
    else {
      const bare = head.replace(/\/\*[^]*?\*\//g, '').trim()
      if (/^@(media|supports|container|layer|scope|starting-style)\b/i.test(bare)) { out += `${head}{`; head = ''; continue }
      const end = closing(i + 1), body = css.slice(i + 1, end)
      out += bare.startsWith('@') ? `${head}{${body}}` : change(head, body)
      head = ''; i = end
    }
  }
  return out + head
}
const BODY = /(?<![\w.#[:-])body(?![\w-])/g, ROOT = /(?<![\w.#[:-])html(?![\w-])|:root(?![\w-])/g
const paints = body => /(?:^|[;\s])background(?:-color|-image)?\s*:/.test(body) ? [...body.matchAll(/(?:^|;)\s*(background[\w-]*\s*:[^;]*)/g)].map(m => m[1]).join('; ') : ''

/** Puts a link beside each button that sends a form to a page. It looks as the button does, and there is only ever one of them. */
function paired(root, address) {
  let any = false
  for (const form of elementsOf(root).filter(e => e.tagName === 'form')) {
    const to = GOAL.exec(attributeOf(form, 'action') ?? '')
    for (const button of elementsOf(form).filter(e => e.tagName === 'button' && (attributeOf(e, 'type') ?? 'submit') === 'submit')) {
      const goal = GOAL.exec(attributeOf(button, 'formaction') ?? '') ?? to, where = goal && address(goal[1], goal[2])
      if (!where) continue
      const looks = attributeOf(button, 'class') ?? '', style = attributeOf(button, 'style'), link = element('a', { class: `${looks} ${VALID}`.trim(), ...(style === undefined ? {} : { style }), ...where })
      link.childNodes = button.childNodes.map(node => (isText(node) ? text(node.value) : copyOf(node)))
      for (const child of link.childNodes) child.parentNode = link
      set(button, 'class', `${looks} ${INVALID}`.trim())
      button.parentNode.childNodes.splice(button.parentNode.childNodes.indexOf(button), 0, link)
      any = true
    }
  }
  return any
}
const copyOf = node => { const [copy] = bodyOf(pageOf(written({ ...node, childNodes: [node], nodeName: '#document-fragment' }))).childNodes; return copy }
/** What a style says of a button it says of the link beside it too, with the same weight. */
const BUTTON = /(?<![\w.#[:-])button(?![\w-])/g, asButton = list => list.replace(BUTTON, `:is(button, a:where(.${VALID}))`)

const REFERS = ['for', 'aria-labelledby', 'aria-describedby', 'aria-controls', 'aria-owns', 'popovertarget', 'commandfor', 'list', 'form', 'headers', 'aria-details', 'aria-activedescendant']

/** `base` stands before the # of every address: nothing in a file, and about:srcdoc in a frame that is written out. `outside` says what becomes of a link that leads to no page. */
export function scoped(pages, { base = '', outside = 'keep', title = 'prototype' } = {}) {
  const read = pages.map(({ id, html }) => { const tree = pageOf(html); return { id, tree, styles: elementsOf(tree).filter(e => e.tagName === 'style').map(e => ({ from: attributeOf(e, 'data-from'), css: cssOf(e) })) } })
  const times = new Map(), names = new Set(pages.map(p => p.id))
  for (const { tree } of read) for (const id of new Set(elementsOf(tree).flatMap(e => attributeOf(e, 'id') ?? []))) times.set(id, (times.get(id) ?? 0) + 1)
  const own = (page, id) => (times.get(id) > 1 ? `${page}-${id}` : id)
  /** A name that several pages have stands for all of them in a style that all of them wear. */
  const everywhere = (whole, id) => { const on = read.filter(p => times.get(id) > 1 && elementsOf(p.tree).some(e => attributeOf(e, 'id') === id)); return on.length ? `:is(${on.map(p => `#${own(p.id, id)}`).join(', ')})` : whole }
  const isShared = css => read.every(p => p.styles.some(s => s.css === css)), faces = new Set(read.flatMap(p => p.styles.filter(s => s.from === 'fonts').flatMap(s => s.css.match(/@font-face \{[^}]*\}/g) ?? [])))
  const shared = css => { const canvas = []; return `${changed(css, (list, body) => { if (list.split(',').some(s => s.trim() === 'body') && paints(body)) canvas.push(`:root { ${paints(body)} }`); return `${asButton(list).replace(BODY, SCREEN).replace(/#([\w-]+)/g, everywhere)}{${body}}` })}\n${canvas.join('\n')}` }
  const alone = (page, css) => {
    const canvas = [], seen = `:root:has(#${idOf(page)}:target, #${idOf(page)} :target)${page === pages[0].id ? ', :root:not(:has(:target))' : ''}`
    const inside = changed(css, (list, body) => {
      if (list.split(',').some(s => s.trim() === 'body') && paints(body)) canvas.push(`${seen} { ${paints(body)} }`)
      return `${asButton(list).replace(BODY, `${SCREEN}:where(:scope)`).replace(ROOT, ':scope').replace(/#([\w-]+)/g, (whole, id) => (times.has(id) ? `#${own(page, id)}` : whole))}{${body}}`
    })
    return `@scope (#${idOf(page)}) {\n${inside}\n}\n${canvas.join('\n')}`
  }
  const styles = [`${SCREEN} { display: block; }`, [...faces].join('\n'), ...read[0].styles.filter(s => s.from !== 'fonts' && isShared(s.css)).map(s => shared(s.css)), ...read.flatMap(p => p.styles.filter(s => s.from !== 'fonts' && !isShared(s.css)).map(s => alone(p.id, s.css)))]
  const screens = read.map(({ id: page, tree }, i) => {
    const address = (to, deep) => (names.has(to) ? { href: `${base}#${deep && times.has(deep) ? own(to, deep) : idOf(to)}` } : undefined), body = bodyOf(tree), pair = paired(body, address)
    for (const e of elementsOf(body)) {
      const id = attributeOf(e, 'id'), href = attributeOf(e, 'href')
      if (id !== undefined) set(e, 'id', own(page, id))
      for (const name of REFERS) { const refers = attributeOf(e, name); if (refers) set(e, name, refers.split(/\s+/).map(one => (times.has(one) ? own(page, one) : one)).join(' ')) }
      if (e.tagName !== 'a' || href === undefined || (attributeOf(e, 'class') ?? '').includes(VALID)) continue
      const goal = GOAL.exec(href), to = goal && address(goal[1], goal[2])
      if (to) { set(e, 'href', to.href); e.attrs = e.attrs.filter(a => a.name !== 'target') }
      else if (href.startsWith('#') && href.length > 1) set(e, 'href', `${base}#${times.has(href.slice(1)) ? own(page, href.slice(1)) : idOf(page)}`)
      else if (outside === 'here' || href === '#') set(e, 'href', `${base}#${idOf(page)}`)
    }
    const markup = written({ nodeName: '#document-fragment', childNodes: body.childNodes.filter(n => !(isElement(n) && n.tagName === 'style')) }).replace(/<style[^>]*>[^]*?<\/style>\s*/g, '')
    return { pair, markup: `<${SCREEN} id="${idOf(page)}"${i ? '' : ' data-entry'}>${markup}</${SCREEN}>` }
  })
  if (screens.some(s => s.pair)) styles.push(PAIR)
  styles.push(`.ds-flow:has(:target) > ${SCREEN}:not(:target, :has(:target)), .ds-flow:not(:has(:target)) > ${SCREEN}:not([data-entry]) { display: none !important; }`)
  return `<!doctype html>\n<html lang="ko"><head>\n<meta charset="utf-8">\n<meta http-equiv="Content-Security-Policy" content="${SEALED}">\n<meta name="viewport" content="width=device-width, initial-scale=1">\n<title>${title}</title>\n${styles.map(css => `<style>\n${css}\n</style>`).join('\n')}\n</head><body><div class="ds-flow">\n${screens.map(s => s.markup).join('\n')}\n</div></body></html>\n`
}

/** `policy` is that of the document around the frames. */
export function framed(pages, { policy = SEALED, title = 'prototype', within = 'about:srcdoc' } = {}) {
  const names = new Set(pages.map(p => p.id)), address = to => (names.has(to) ? { href: `#${idOf(to)}`, target: '_parent' } : undefined)
  const frames = pages.map(({ id: page, html }, i) => {
    const tree = pageOf(html), body = bodyOf(tree)
    if (paired(body, address)) body.childNodes.push(element('style', {}, PAIR))
    for (const e of elementsOf(tree)) {
      if (e.tagName === 'style') { const css = cssOf(e); if (css.search(BUTTON) >= 0) e.childNodes = element('style', {}, changed(css, (list, declared) => `${asButton(list)}{${declared}}`)).childNodes; continue }
      const href = attributeOf(e, 'href')
      if (e.tagName !== 'a' || href === undefined || (attributeOf(e, 'class') ?? '').includes(VALID)) continue
      const goal = GOAL.exec(href), to = goal && address(goal[1])
      if (to) for (const [name, value] of Object.entries(to)) set(e, name, value)
      else if (href.startsWith('#')) set(e, 'href', `${within}${href}`)
      else set(e, 'target', '_blank')
    }
    const source = written(tree).replaceAll('&', '&amp;').replaceAll('"', '&quot;')
    return `<iframe id="${idOf(page)}"${i ? '' : ' data-entry'} title="${page}" srcdoc="${source}"></iframe>`
  })
  return `<!doctype html>\n<html lang="ko"><head>\n<meta charset="utf-8">\n<meta http-equiv="Content-Security-Policy" content="${policy}">\n<meta name="viewport" content="width=device-width, initial-scale=1">\n<title>${title}</title>\n<style>
html, body { margin: 0; height: 100%; }
iframe { display: block; width: 100%; height: 100%; border: 0; }
body:has(:target) > iframe:not(:target), body:not(:has(:target)) > iframe:not([data-entry]) { display: none; }
</style>\n</head><body>\n${frames.join('\n')}\n</body></html>\n`
}
