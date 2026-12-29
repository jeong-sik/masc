// Takes out of a page what no drawing has: what runs, and what a page fetches by
// itself from elsewhere. What is drawn, what leaves and what a release hands
// over all go through here, so nothing comes to life in one of them that whoever
// chose the drawing did not see.
import type { DefaultTreeAdapterTypes as Tree } from 'parse5'
import { LOST, MARK } from './expand.ts'
import { attributeOf, isElement, isStyles, nodesOf, pageOf, written } from './tree.ts'

export interface Stilled {
  /** What would run, by its name or by its place. */
  readonly runs: readonly string[]
  /** The addresses that would be fetched. */
  readonly fetched: readonly string[]
}

/** What an attribute is for the part that its element stands for: a word, or an address that is fetched. No part asks for the others. */
export type Asked = 'word' | 'address' | undefined

// They run, or hold what a script would draw.
const RUNNING = new Set(['script', 'noscript', 'template'])
/** What an animation of a drawing can make run: the address of a link, and any name that somebody else fills in. */
const TURNED = /^(?:xlink:)?href$|^on|\{/i
export const ADDRESSES: ReadonlySet<string> = new Set(['href', 'src', 'action', 'formaction', 'data'])
/** An address that runs. A browser passes over the unseen letters before it. */
export const RUNS = /^[\0- ]*javascript:/i

/** Nothing is fetched for these: none at all, a place on the page itself, a hole for a site to fill, and what the page brings along. */
const OWN = /^[\0- ]*(?:$|[#{]|about:|asset:|data:)/i, BROUGHT = /^[\0- ]*(?:asset|data):/i
/** What a page fetches by itself, as `element.attribute`. A link and a form wait for somebody. */
const PICTURES = new Set(['img.src', 'source.src', 'input.src', 'video.src', 'video.poster', 'audio.src', 'track.src', 'image.href', 'feImage.href', ...['body', 'table', 'thead', 'tbody', 'tfoot', 'tr', 'td', 'th'].map(tag => `${tag}.background`)])
/** The same for what is a page or a drawing of its own there. Brought along it would run, and a sealed page opens none. */
const PAGES = new Set(['iframe.src', 'frame.src', 'embed.src', 'object.data', 'use.href'])
const SETS = new Set(['img.srcset', 'source.srcset'])
/** Those that an element shows itself. No film plays in a drawing, so its poster is all that is seen of it. */
const SHOWN = new Set(['img.src', 'img.srcset', 'input.src', 'video.poster'])
/** An address of a set, which can have commas inside it, and the size that is written after it. */
const ONE_OF_A_SET = /([^\s,]+(?:,+[^\s,]+)*)(?:\s[^,]*)?/g
// They only call at other places ahead of time.
const AHEAD = /\b(?:preconnect|dns-prefetch|prefetch|preload|modulepreload|prerender)\b/i
const FONT_SERVICE = /^\s*(?:https?:)?\/\/fonts\.(?:googleapis|gstatic)\.com\b/i

/** The attributes of a drawing that hold what a style can hold. */
const PAINTS = new Set(['style', 'fill', 'stroke', 'filter', 'mask', 'clip-path', 'cursor', 'marker', 'marker-start', 'marker-mid', 'marker-end'])
/** Pieces of a style, for an expression that reads one. What is left open ends with the line or the text. */
export const COMMENT = /\/\*[^]*?(?:\*\/|$)/.source, WORDS = /(?:"(?:[^"\\\n]|\\[^]?)*(?:"|$|(?=\n))|'(?:[^'\\\n]|\\[^]?)*(?:'|$|(?=\n)))/.source
/** Whatever a style can fetch, and what only looks like it: a comment, the name of a namespace, the type of a picture, and words. */
const IN_STYLE = new RegExp([
  String.raw`${COMMENT}|@namespace\b[^;{]*|\btype\([^)]*(?:\)|$)`,
  // An address of the font service has semicolons in it.
  String.raw`(@import\b(?:${WORDS}|url\([^)"']*(?:\)|$)|[^;"'{])*;?)`,
  String.raw`(@font-face\s*\{(?:${COMMENT}|${WORDS}|url\([^)"']*(?:\)|$)|[^{}"'])*\}?)`,
  String.raw`(\bimage-set\()((?:${WORDS}|\([^()]*\)|[^()"'])*)`,
  String.raw`\burl\(\s*(?:(${WORDS})[^)]*|([^)"']*))(?:\)|$)`,
  `(${WORDS})`,
].join('|'), 'gi')
/** An address that is as empty as one that nobody answered, wherever a style can have one. */
const NOWHERE = 'data:,', GONE = `url("${NOWHERE}")`

/**
 * Takes it out and tells it. Says nothing of what changes no drawing: the page has its letters in it, and is written in UTF-8.
 * A marked element that loses its picture keeps the address in an attribute of ours, so that the eyes can tell which place is empty.
 * Where parts stand as elements, `asks` says what one makes of an attribute, whatever its name is.
 */
export function still(root: Tree.ParentNode, asks: (element: Tree.Element, attribute: string) => Asked = () => undefined): Stilled {
  const runs: string[] = [], fetched: string[] = []
  /** The address as it stays, if it does. The words of a hole for when nothing is given are an address too. */
  const own = (address: string): string | undefined => {
    if (!OWN.test(address)) { fetched.push(address.trim()); return undefined }
    const [, hole = '', otherwise = '', rest = ''] = /^([\0- ]*\{[\w-]+)=([^}]*)\}([^]*)$/.exec(address) ?? []
    if (!hole || OWN.test(otherwise + rest)) return address
    fetched.push((otherwise + rest).trim())
    return `${hole}}${rest}`
  }
  const styled = (css: string, inSet = false): string => css.replace(IN_STYLE, (whole, imported?: string, font?: string, set?: string, choices = '', quoted?: string, bare?: string, words?: string) => {
    if (set) return `${set}${styled(choices, true)}`
    if (imported) {
      const [, address = ''] = /^@import\s*(?:url\(\s*)?["']?([^"')]*)/i.exec(imported) ?? []
      if (OWN.test(address)) runs.push('@import')
      else if (!FONT_SERVICE.test(address)) fetched.push(address.trim())
      return ''
    }
    if (font) {
      const rule = `@${styled(font.slice(1))}`
      // Nothing of the font is here. Beside a rule that has it, a browser can still go to this one and then take the next family.
      return font.endsWith('}') && rule.includes(GONE) && !/\burl\(/i.test(rule.replaceAll(GONE, '')) ? '' : rule
    }
    // Words are an address in a set of pictures alone.
    const address = (quoted ?? (inSet ? words : undefined))?.replace(/^["']|["']$/g, '') ?? bare?.trim(), now = address === undefined ? undefined : own(address)
    return now === address ? whole : words ? `"${now ?? NOWHERE}"` : `url("${now ?? NOWHERE}")`
  })

  const stays = (node: Tree.ChildNode): boolean => {
    if (!isElement(node)) return true
    const { tagName: name } = node, said = (attribute: string) => attributeOf(node, attribute) ?? '', href = said('href'), goes = (list: string[], what: string) => { list.push(what); return false }
    if (RUNNING.has(name)) return goes(runs, name)
    if ((name === 'set' || name === 'animate') && TURNED.test(said('attributeName'))) return goes(runs, `${name} of ${said('attributeName')}`)
    if (name === 'meta') {
      const rule = said('http-equiv').toLowerCase()
      return rule === 'refresh' || rule === 'content-security-policy' ? goes(runs, `meta ${rule}`) : rule !== 'content-type' && attributeOf(node, 'charset') === undefined
    }
    // It turns every address of the page, and in a site those of the site.
    if (name === 'base' && href) return goes(fetched, href)
    if (name !== 'link') return true
    if (FONT_SERVICE.test(href) || AHEAD.test(said('rel'))) return false
    if (/\bicon\b/i.test(said('rel'))) return own(href) !== undefined
    // The other kinds only name something.
    return !href || !/\b(?:stylesheet|manifest)\b/i.test(said('rel')) || (OWN.test(href) ? goes(runs, name) : goes(fetched, href.trim()))
  }
  for (const node of nodesOf(root)) {
    if ('childNodes' in node) node.childNodes = node.childNodes.filter(stays)
    if (isStyles(node)) node.value = styled(node.value)
    if (!isElement(node)) continue
    const mark = attributeOf(node, MARK), at = mark ?? node.tagName
    let lost: string | undefined
    node.attrs = node.attrs.flatMap(one => {
      const { name, value } = one, asked = asks(node, name), what = `${node.tagName}.${name}`, next = fetched.length, as = (now: string | undefined) => (now === undefined ? [] : now === value ? one : { ...one, value: now })
      if (asked) return asked === 'word' ? one : as(own(value))
      if (/^on[a-z]+$/.test(name) || (ADDRESSES.has(name) && RUNS.test(value.replace(/[\t\n\r]/g, ''))) || (PAGES.has(what) && BROUGHT.test(value))) { runs.push(`${name} of ${at}`); return [] }
      if (PICTURES.has(what) || PAGES.has(what) || SETS.has(what)) {
        const now = !SETS.has(what) ? own(value) : [...value.matchAll(ONE_OF_A_SET)].filter(([, address = '']) => own(address) !== address).length ? undefined : value
        if (SHOWN.has(what)) lost ??= fetched[next]
        return as(now)
      }
      if (PAINTS.has(name)) return as(styled(value))
      if (name !== 'srcdoc') return one
      const frame = stillText(value, pageOf)
      runs.push(...frame.runs.map(run => `${run} in ${at}`)); fetched.push(...frame.fetched)
      return as(frame.text)
    })
    if (mark !== undefined && lost !== undefined) node.attrs.push({ name: LOST, value: lost })
  }
  return { runs: [...Map.groupBy(runs, run => run)].map(([run, { length }]) => (length > 1 ? `${length}x ${run}` : run)), fetched: [...new Set(fetched)] }
}

/** The same for a text, by the tree that is read from it. One that has nothing of this stays letter for letter. */
export function stillText(source: string, read: (source: string) => Tree.ParentNode, asks?: (element: Tree.Element, attribute: string) => Asked): Stilled & { readonly text: string } {
  const tree = read(source), before = written(tree), out = still(tree, asks), after = written(tree)
  return { ...out, text: after === before ? source : after }
}
