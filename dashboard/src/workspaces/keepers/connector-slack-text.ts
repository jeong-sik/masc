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

export type SlackList = {
  readonly type: 'list'
  readonly rows: { runs: SlackRun[]; nested: SlackList[] }[]
  readonly ordered: boolean
  readonly start: number
}

export type MessageBlock =
  | { readonly type: 'section' | 'quote'; readonly runs: readonly SlackRun[] }
  | { readonly type: 'code'; readonly text: string }
  | SlackList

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
  const text = !active && label && label !== target ? label + ' (' + target + ')' : label ?? target
  return { text, href: href ?? undefined }
}

type SlackMode = 'linked' | 'transcript' | 'approval'

// Match a whole bare URL before its path or query can be interpreted as
// Slack emphasis or emoji. Bare URLs remain plain text in every reader.
const inlineTokens = new RegExp([
  /`([^`\n]+)`/.source,
  /<(https:\/\/[^\s<>|]+)(?:\|([^<>\n]+))?>/.source,
  /<([#@])([\w-]+)(?:\|([^<>\n]+))?>/.source,
  /<!(here|channel|everyone)>/.source,
  /<!subteam\^([\w-]+)(?:\|([^<>\n]+))?>/.source,
  /(?<![\p{L}\p{N}_])(?<marker>[*_~])([^\s*_~\n](?:[^*_~\n]*?[^\s*_~\n])?)\k<marker>(?:(?![\p{L}\p{N}_])|(?=\p{Script=Hangul}))/u.source,
  /:([+\w-]+):/.source,
  /([Hh][Tt][Tt][Pp][Ss]?:\/\/[^\s<>]+)/.source,
].join('|'), 'gu')

// Only recognize Slack delimiters, never pass a message to an HTML parser.
function inline(text: string, mode: SlackMode): SlackRun[] {
  const result: SlackRun[] = []
  let offset = 0
  for (const match of text.matchAll(inlineTokens)) {
    if (offset < match.index) result.push({ text: unescapeSlack(text.slice(offset, match.index)) })
    const [token, code, url, label, prefix, id, name, broadcast, group, alias, marker, marked, emoji, bare] = match
    if (code) result.push({ text: unescapeSlack(code), code: true })
    else if (url) result.push(link(unescapeSlack(url), label && unescapeSlack(label), mode === 'linked'))
    else if (bare) result.push({ text: unescapeSlack(bare) })
    else if (id || group) {
      // An approval must identify the actual destination even if two
      // recipients share a display name. The history reader keeps raw IDs.
      if (mode === 'approval') {
        const display = group ? '@' + (alias ? unescapeSlack(alias).replace(/^@/, '') : '그룹')
          : prefix + (name ? unescapeSlack(name) : id!)
        const suffix = group || name ? ' (' + (group ?? id) + ')' : ''
        result.push({ text: display + suffix, mention: true })
      } else if (name) result.push({ text: prefix + unescapeSlack(name), mention: true })
      else result.push({ text: unescapeSlack(token) })
    } else if (broadcast) result.push({ text: '@' + broadcast, mention: true })
    else if (marked) result.push({
      text: unescapeSlack(marked), bold: marker === '*', italic: marker === '_', strike: marker === '~',
    })
    else if (emoji) result.push({ text: slackEmoji(emoji) })
    offset = match.index + token.length
  }
  if (offset < text.length) result.push({ text: unescapeSlack(text.slice(offset)) })
  return result
}

function mrkdwn(text: string, mode: SlackMode) {
  const blocks: MessageBlock[] = []
  const prose = (source: string) => {
    let lines: string[] = []
    let quote = false
    function flush() {
      const value = lines.join('\n')
      if (value.trim()) blocks.push({ type: quote ? 'quote' : 'section', runs: inline(value, mode) })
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
    if (start < 0) { prose(text.slice(offset)); break }
    prose(text.slice(offset, start).replace(/\r?\n$/, ''))
    const end = text.indexOf('```', start + 3)
    if (end < 0) {
      blocks.push({ type: 'section', runs: [{ text: text.slice(start) }] })
      break
    }
    // The diff reader already consumes the final line terminator.
    const value = text.slice(start + 3, end).replace(/^\r?\n/, '')
    blocks.push({ type: 'code', text: unescapeSlack(value) })
    offset = end + 3
    if (text[offset] === '\n') offset++
  }
  return blocks
}

const slackPosts = new Set(['post_message', 'send_message', 'chat.postMessage', 'slack_post_message', 'slack_send_message'])
export function isSlackPost(provider: string, name: string) {
  return provider === 'slack' && slackPosts.has(name)
}

export function slackApprovalText(text: string) {
  return mrkdwn(text, 'approval')
}

function richRuns(raw: unknown, preformatted = false) {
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
      runs.push({ ...link(asString(item.url)!, asString(item.text), !preformatted && !marks.code), ...marks })
    } else if (item.type === 'emoji' && asString(item.name)) {
      const name = asString(item.name)!
      runs.push({ text: preformatted || marks.code ? ':' + name + ':' : slackEmoji(name), ...marks })
    } else return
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
      else if (section.type === 'mrkdwn') blocks.push(...mrkdwn(section.text, 'linked'))
      else return
      continue
    }
    if (block.type !== 'rich_text' || !Array.isArray(block.elements)) return
    const lists: SlackList[] = []
    for (const element of block.elements) {
      const item = asRecord(element)
      if (!item || hasError(item)) return
      if (item.type === 'rich_text_list') {
        if (!Array.isArray(item.elements) || !['ordered', 'bullet'].includes(asString(item.style, ''))) return
        // A nested list needs a real parent. Never allocate padding from the wire value.
        const depth = item.indent ?? 0
        if (typeof depth !== 'number' || !Number.isSafeInteger(depth) || depth < 0 || depth > lists.length) return
        const rows: SlackList['rows'] = []
        for (const child of item.elements) {
          const section = asRecord(child)
          if (!section || hasError(section) || section.type !== 'rich_text_section') return
          const runs = richRuns(section.elements)
          if (!runs?.some(run => run.text.trim())) return
          rows.push({ runs, nested: [] })
        }
        const start = typeof item.offset === 'number' && Number.isSafeInteger(item.offset) ? item.offset + 1 : 1
        const parent = depth ? lists[depth - 1]?.rows.at(-1)?.nested : blocks
        if (!parent) return
        const list: SlackList = { type: 'list', ordered: item.style === 'ordered', rows, start }
        parent.push(list)
        lists.length = depth
        lists.push(list)
      } else {
        lists.length = 0
        const runs = richRuns(item.elements, item.type === 'rich_text_preformatted')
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

function plain(blocks: readonly MessageBlock[], indent = ''): string {
  const join = (runs: readonly SlackRun[]) => runs.map(run => run.text).join('')
  return blocks.map(block => {
    if (block.type !== 'list') return block.type === 'code' ? block.text : join(block.runs)
    return block.rows.map(({ runs, nested }, i) =>
      indent + (block.ordered ? block.start + i + '. ' : '- ') + join(runs)
      + (nested.length ? '\n' + plain(nested, indent + '  ') : '')).join('\n')
  }).join('\n')
}

export function slackText(row: Row, transcript: boolean) {
  const original = typeof row.text === 'string' && row.text.trim() ? row.text : undefined
  const rich = richBlocks(row.blocks)
  const text = rich?.length && plain(rich)
  if (text && text.trim()) return { excerpt: text, message: rich }
  const blocks = original && row.mrkdwn !== false ? mrkdwn(original, transcript ? 'transcript' : 'linked') : undefined
  const excerpt = blocks?.length ? plain(blocks) || original : original
  return { excerpt, message: blocks?.length ? blocks : undefined }
}
