import { parseTree, type Node, type ParseError } from 'jsonc-parser'
import { html } from '../../lib/html'
import { ConnectorSlackBody } from './connector-slack-body'
import { isSlackPost, slackApprovalText } from './connector-slack-text'

const labels = new Map([
  ['channel', '채널'], ['channel_id', '채널 ID'], ['text', '내용'], ['thread_ts', '스레드'],
  ['owner', '소유자'], ['repo', '저장소'], ['branch', '브랜치'], ['path', '경로'],
  ['title', '제목'], ['subject', '제목'], ['body', '본문'], ['message', '메시지'],
  ['to', '받는 사람'], ['cc', '참조'], ['bcc', '숨은 참조'], ['query', '쿼리'], ['secret', '민감값'],
])
const envelope = new Set([
  'provider_id', 'remote_name', 'account', 'arguments', 'read_only', 'provider_authority_sha256', 'input_schema',
])

// Never collapse duplicate keys or round a large ID in a request being reviewed.
function fields(node?: Node) {
  if (node?.type !== 'object') return null
  const result = new Map<string, Node>()
  for (const property of node.children ?? []) {
    const [key, value] = property.children ?? []
    if (typeof key?.value !== 'string' || !value || result.has(key.value)) return null
    result.set(key.value, value)
  }
  return result
}

/** Only for a server-identified Gate operation. All values come from the
 * already masked input. Nested arguments keep every byte of their JSON. */
export function formatIdentityArguments(masked: string) {
  const errors: ParseError[] = []
  const input = fields(parseTree(masked, errors, { disallowComments: true }))
  if (!input || errors.length || [...input.keys()].some(k => !envelope.has(k))) return null
  const provider = input.get('provider_id')
  const name = input.get('remote_name')
  const account = input.get('account')
  const args = fields(input.get('arguments'))
  if (provider?.type !== 'string' || name?.type !== 'string' || (account && account.type !== 'string')
    || !args?.size || [...args.keys()].some(k => !/^[a-zA-Z_][\w.-]*$/u.test(k))) return null

  const token = (node: Node) => masked.slice(node.offset, node.offset + node.length)
  const value = (node: Node) => {
    const raw = token(node)
    // Leave escapes, padding, empty strings and JSON-like scalars explicit.
    if (node.type === 'string' && node.value && node.value === node.value.trim()
      && raw.slice(1, -1) === node.value && !/^(?:null|true|false|-?\d|\[|\{)/u.test(node.value)) return node.value
    return raw
  }
  // Slack uses text as a fallback for blocks. Only format it as the message
  // when it is the actual body. Keep links inert and mention IDs visible.
  const text = args.get('text')
  const channel = args.get('channel') ?? args.get('channel_id')
  const post = isSlackPost(provider.value, name.value)
    && !args.has('blocks') && !args.has('attachments') && !(args.has('channel') && args.has('channel_id'))
    && channel?.type === 'string' && channel.value.trim() !== '' && text?.type === 'string' && text.value.trim() !== ''
    && text.value !== '[REDACTED]' && channel.value !== '[REDACTED]' && input.get('read_only')?.value !== true
  const message = post && text && !args.has('parse') && !args.has('link_names')
    && (!args.has('mrkdwn') || args.get('mrkdwn')?.value === true)
    ? slackApprovalText(text.value) : undefined
  return html`<div className="ct-gate-args" data-preview=${post ? 'slack' : undefined}>
    <div className="ct-gate-args-target">
      ${post ? html`<strong>전송 전 미리보기</strong>` : html`<bdi>${provider.value} / ${name.value}</bdi>`}
      ${account && html`<span>연결 계정 <bdi>${value(account)}</bdi></span>`}
    </div>
    <dl>${[...args].map(([key, node]) => html`<div key=${key} data-field=${key}>
      <dt>${labels.get(key)}<code>${key}</code></dt>
      <dd>${post && node === text
        ? message?.length ? html`<${ConnectorSlackBody} blocks=${message} />` : html`<bdi>${text.value}</bdi>`
        : html`<bdi>${value(node)}</bdi>`}</dd>
    </div>`)}</dl>
    ${post && html`<small className="ct-gate-method"><bdi>${provider.value} / ${name.value}</bdi></small>`}
  </div>`
}
