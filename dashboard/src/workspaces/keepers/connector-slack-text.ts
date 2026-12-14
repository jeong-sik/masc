import { asRecord, asString } from '../../lib/json-coerce'
import { hasError, serviceLink, type Row } from './connector-model'

export type SlackRun = {
  readonly text: string
  readonly bold?: boolean
  readonly italic?: boolean
  readonly strike?: boolean
  readonly code?: boolean
  readonly mention?: boolean
  readonly href?: string
}

export type MessageBlock =
  | { readonly type: 'section' | 'quote'; readonly runs: readonly SlackRun[] }
  | { readonly type: 'code'; readonly text: string }
  | { readonly type: 'list'; readonly rows: readonly SlackRun[][]; readonly ordered: boolean; readonly start: number }

const icons = new Map([
  ['+1', '👍'], ['thumbsup', '👍'], ['eyes', '👀'], ['heart', '❤️'], ['tada', '🎉'],
  ['white_check_mark', '✅'], ['pray', '🙏'], ['rocket', '🚀'], ['raised_hands', '🙌'], ['fire', '🔥'],
  ['warning', '⚠️'], ['sparkles', '✨'], ['wave', '👋'], ['clap', '👏'], ['memo', '📝'],
])

export function slackEmoji(name: string) {
  return icons.get(name) ?? ':' + name + ':'
}

// Slack assigns special meaning to these three entities only. Keep all
// other characters literal, including angle brackets in source code.
function unescapeSlack(text: string) {
  return text.replaceAll('&lt;', '<').replaceAll('&gt;', '>').replaceAll('&amp;', '&')
}

function link(target: string, label: string | undefined, active: boolean): SlackRun {
  const href = active ? serviceLink(target, 'github.com', 'docs.google.com', 'drive.google.com',
    '.atlassian.net', 'www.notion.so', 'notion.so', 'app.asana.com', 'www.figma.com') : null
  return { text: label ?? target, href: href ?? undefined }
}

// Only recognize Slack delimiters, never pass a message to an HTML parser.
function inline(text: string, active: boolean): SlackRun[] {
  const result: SlackRun[] = []
  const tokens = /`([^`\n]+)`|<(https:\/\/[^\s<>|]+)(?:\|([^<>\n]+))?>|<([#@])[\w-]+\|([^<>\n]+)>|<!((?:here|channel|everyone))>|(?<![\p{L}\p{N}_])([*_~])([^\s*_~\n](?:[^*_~\n]*?[^\s*_~\n])?)\7(?![\p{L}\p{N}_])|:([+\w-]+):/gu
  let offset = 0
  for (const match of text.matchAll(tokens)) {
    if (offset < match.index) result.push({ text: unescapeSlack(text.slice(offset, match.index)) })
    const [token, code, url, label, prefix, name, broadcast, marker, marked, emoji] = match
    if (code) result.push({ text: unescapeSlack(code), code: true })
    else if (url) result.push(link(unescapeSlack(url), label && unescapeSlack(label), active))
    else if (name) result.push({ text: prefix + unescapeSlack(name), mention: true })
    else if (broadcast) result.push({ text: '@' + broadcast, mention: true })
    else if (marked) result.push({
      text: unescapeSlack(marked), bold: marker === '*', italic: marker === '_', strike: marker === '~',
    })
    else if (emoji) result.push({ text: slackEmoji(emoji) })
    offset = match.index + token.length
  }
  if (offset < text.length) result.push({ text: unescapeSlack(text.slice(offset)) })
  return result
}

function mrkdwn(text: string, active: boolean) {
  const blocks: MessageBlock[] = []
  const prose = (source: string) => {
    let lines: string[] = []
    let quote = false
    function flush() {
      const value = lines.join('\n')
      if (value.trim()) blocks.push({ type: quote ? 'quote' : 'section', runs: inline(value, active) })
      lines = []
    }
    for (const line of source.split('\n')) {
      const mark = /^(?:>|&gt;) ?/.exec(line)
      if (quote !== !!mark) { flush(); quote = !!mark }
      lines.push(mark ? line.slice(mark[0].length) : line)
    }
    flush()
  }
  let offset = 0
  while (offset < text.length) {
    const start = text.indexOf('```', offset)
    const end = start < 0 ? -1 : text.indexOf('```', start + 3)
    if (end < 0) { prose(text.slice(offset)); break }
    prose(text.slice(offset, start).replace(/\r?\n$/, ''))
    const value = text.slice(start + 3, end).replace(/^\r?\n/, '').replace(/\r?\n$/, '')
    blocks.push({ type: 'code', text: unescapeSlack(value) })
    offset = end + 3
    if (text[offset] === '\n') offset++
  }
  return blocks
}

function richRuns(raw: unknown) {
  if (!Array.isArray(raw)) return
  const runs: SlackRun[] = []
  for (const value of raw) {
    const item = asRecord(value)
    if (!item || hasError(item)) return
    const style = asRecord(item.style)
    const marks = { bold: style?.bold === true, italic: style?.italic === true,
      code: style?.code === true, strike: style?.strike === true }
    if (item.type === 'text' && typeof item.text === 'string') runs.push({ text: item.text, ...marks })
    else if (item.type === 'link' && asString(item.url)) {
      runs.push({ ...link(asString(item.url)!, asString(item.text), true), ...marks })
    } else if (item.type === 'emoji' && asString(item.name)) runs.push({ text: slackEmoji(asString(item.name)!) })
    else return
  }
  return runs
}

// Prefer a fully understood message. A partial Block Kit interpretation
// must not replace the sender's complete text with a subset of the message.
function richBlocks(raw: unknown) {
  if (!Array.isArray(raw)) return
  const blocks: MessageBlock[] = []
  for (const value of raw) {
    const block = asRecord(value)
    if (!block || hasError(block)) return
    if (block.type === 'section' && !block.accessory && !block.fields) {
      const section = asRecord(block.text)
      if (!section || hasError(section) || typeof section.text !== 'string') return
      if (section.type === 'plain_text') blocks.push({ type: 'section', runs: [{ text: unescapeSlack(section.text) }] })
      else if (section.type === 'mrkdwn') blocks.push(...mrkdwn(section.text, true))
      else return
      continue
    }
    if (block.type !== 'rich_text' || !Array.isArray(block.elements)) return
    for (const element of block.elements) {
      const item = asRecord(element)
      if (!item || hasError(item)) return
      if (item.type === 'rich_text_list') {
        if (!Array.isArray(item.elements) || !['ordered', 'bullet'].includes(asString(item.style, ''))) return
        const rows: SlackRun[][] = []
        for (const child of item.elements) {
          const section = asRecord(child)
          if (!section || hasError(section) || section.type !== 'rich_text_section') return
          const runs = richRuns(section.elements)
          if (!runs) return
          rows.push(runs)
        }
        const start = typeof item.offset === 'number' && Number.isSafeInteger(item.offset) ? item.offset + 1 : 1
        blocks.push({ type: 'list', ordered: item.style === 'ordered', rows, start })
      } else {
        const runs = richRuns(item.elements)
        if (!runs) return
        if (item.type === 'rich_text_preformatted') blocks.push({ type: 'code', text: runs.map(r => r.text).join('') })
        else if (item.type === 'rich_text_quote') blocks.push({ type: 'quote', runs })
        else if (item.type === 'rich_text_section') blocks.push({ type: 'section', runs })
        else return
      }
    }
  }
  return blocks
}

function plain(blocks: readonly MessageBlock[]) {
  const join = (runs: readonly SlackRun[]) => runs.map(run => run.text).join('')
  return blocks.map(block => block.type === 'list' ? block.rows.map(join).join('\n')
    : block.type === 'code' ? block.text : join(block.runs)).join('\n')
}

export function slackText(row: Row, transcript: boolean) {
  const original = asString(row.text)
  const rich = richBlocks(row.blocks)
  const blocks = rich?.length && plain(rich).trim() ? rich
    : original && row.mrkdwn !== false ? mrkdwn(original, !transcript) : undefined
  const excerpt = blocks?.length ? plain(blocks) || original : original
  return { excerpt, message: blocks?.length ? blocks : undefined }
}
