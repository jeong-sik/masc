/** The files that a person brings to the board, made into the one text that the studio reads. */

import { ALLOWED_IMAGE_TYPES, fileExtensionOf, resolveAttachmentMimeType } from '../../components/attachments/validation'
import { keepLeadingNewlines } from '../../lib/artifact-html-dom'
import { err, ok, type Result } from '../../lib/result'
import { formatBytes } from '../settings/settings-number-format'
import type { Acts } from './design-line'

type Sent = Acts['import']

export interface Thing {
  readonly sent: Sent
  /** Style sheets that the page links to, which nobody brought. */
  readonly without: readonly string[]
}

const KINDS: Readonly<Record<string, Sent['from']>> = {
  '.html': 'page', '.htm': 'page', '.css': 'css', '.json': 'tokens', '.md': 'design.md', '.markdown': 'design.md',
}
const kindOf = ({ name }: File) => KINDS[fileExtensionOf(name)]

/** For a file picker. A phone knows some of them by their media type alone. */
export const ACCEPTED = [...Object.keys(KINDS), 'text/html', 'text/css', 'application/json', 'text/markdown'].join(',')

/** The worker reads no more (design_studio_elsewhere.ml). Said here, nobody waits while it is sent there. */
const LARGEST = 1024 * 1024

/** Why this is not taken, with what makes it smaller. `null` when it is not too large. */
export const tooLarge = (name: string, size: number, remedy: string): string | null => size > LARGEST
  ? `${name} · 1 MiB를 넘어서 가져오지 못합니다(${formatBytes(size)}). ${remedy}`
  : null

const isImage = (file: File) => ALLOWED_IMAGE_TYPES.includes(resolveAttachmentMimeType(file))

async function textOf(file: File): Promise<Result<string, string>> {
  let bytes: ArrayBuffer
  try {
    bytes = await file.arrayBuffer()
  } catch {
    return err(`${file.name} · 읽지 못했습니다. 폴더라면 그 안의 파일을 골라 주세요.`)
  }
  try {
    return ok(new TextDecoder('utf-8', { fatal: true }).decode(bytes))
  } catch {
    return err(`${file.name} · UTF-8 글이 아닙니다. UTF-8로 저장해서 다시 가져와 주세요.`)
  }
}

/** The name of the file at the end of an address, as the disk has it. A Mac writes 한 in three letters there. */
function fileAt(address: string): string {
  const last = address.replace(/[?#].*$/, '').split('/').at(-1) ?? ''
  try {
    return decodeURIComponent(last).normalize('NFC')
  } catch {
    return last
  }
}

/** Not in a file beside the page. */
const ELSEWHERE = /^(?:[a-z][a-z\d+.-]*:|\/\/)/i

/** The page with these style sheets in it: where it links to them, or else at the end of its head. */
function joined(page: string, sheets: ReadonlyMap<string, string>) {
  const tree = new DOMParser().parseFromString(page, 'text/html')
  const styled = (css: string, media: string | null) => {
    const style = tree.createElement('style')
    if (media !== null) style.setAttribute('media', media)
    style.textContent = css.replace(/<\/(?=style)/gi, '<\\/')
    return style
  }
  const put = new Set<string>()
  const without: string[] = []
  for (const link of tree.querySelectorAll('link[href]')) {
    const relation = (link.getAttribute('rel') ?? '').toLowerCase().split(/\s+/)
    if (!relation.includes('stylesheet') || relation.includes('alternate')) continue
    const address = (link.getAttribute('href') ?? '').trim()
    const name = fileAt(address)
    const css = sheets.get(name)
    if (css !== undefined) {
      link.replaceWith(styled(css, link.getAttribute('media')))
      put.add(name)
    } else if (name !== '' && !ELSEWHERE.test(address)) without.push(name)
  }
  for (const [name, css] of sheets) if (!put.has(name)) tree.head.append(styled(css, null))

  const hasStyles = tree.querySelector('[style]') !== null
    || Array.from(tree.querySelectorAll('style')).some(style => style.textContent?.trim())
  if (sheets.size === 0) return { text: page, without, hasStyles }
  keepLeadingNewlines(tree)
  return { text: `${tree.doctype === null ? '' : '<!doctype html>\n'}${tree.documentElement.outerHTML}`, without, hasStyles }
}

/** A page goes with its style sheets, and style sheets go together. Everything else comes alone. */
export async function thingOf(files: readonly File[]): Promise<Result<Thing, string>> {
  const strange = files.find(file => kindOf(file) === undefined)
  if (strange !== undefined) {
    return err(isImage(strange)
      ? `${strange.name} · 그림은 시안이 되지 않습니다. 「새 화면」에서 참고 화면으로 붙여 주세요.`
      : `${strange.name} · HTML, CSS, 토큰 JSON, DESIGN.md를 가져올 수 있습니다.`)
  }
  const main = files.find(file => kindOf(file) === 'page') ?? files[0]
  const from = main && kindOf(main)
  const others = files.filter(file => file !== main)
  const goTogether = others.length === 0
    || ((from === 'page' || from === 'css') && others.every(file => kindOf(file) === 'css'))
  if (main === undefined || from === undefined || !goTogether) {
    return err('한 번에 하나씩 가져와 주세요. HTML은 그 CSS 파일과 함께 가져올 수 있습니다.')
  }
  const size = files.reduce((sum, file) => sum + file.size, 0)
  const refusal = tooLarge(main.name, size, '글자로 박아 넣은 그림과 글꼴을 빼면 작아집니다.')
  if (refusal !== null) return err(refusal)

  const read = await textOf(main)
  if (!read.ok) return read
  const sheets = new Map<string, string>()
  for (const file of others) {
    const css = await textOf(file)
    if (!css.ok) return css
    sheets.set(file.name.normalize('NFC'), css.value)
  }
  const { text, without, hasStyles } = from === 'page' ? joined(read.value, sheets)
    : { text: [read.value, ...sheets.values()].join('\n'), without: [], hasStyles: true }
  if (without.length > 0 && !hasStyles) {
    return err(`${main.name} · 스타일이 다른 파일에 있습니다. ${without.join(', ')} 파일도 함께 가져와 주세요.`)
  }
  const called = main.name.slice(0, -fileExtensionOf(main.name).length).trim() || main.name
  return ok({ sent: { from, text, called, brief: main.name }, without })
}
