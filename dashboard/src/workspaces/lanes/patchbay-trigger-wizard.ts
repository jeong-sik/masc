/**
 * Guided Patchbay connections. Selecting a catalog entry only prepares a local
 * form. Saving the declaration, provisioning a key and wiring a patch have
 * independent outcomes. A test signal is a separate, explicit operation.
 *
 * Signing keys and local bridge tokens stay in component memory. Displayed
 * commands use placeholders until the operator opts in.
 */

import { html } from '../../lib/html'
import { connectorTimelinePath } from '../../routes/paths'
import {
  useCallback,
  useEffect,
  useEffectEvent,
  useMemo,
  useRef,
  useState,
  type KeyboardEvent as ReactKeyboardEvent,
  type SyntheticEvent,
} from 'react'
import {
  ArrowLeft,
  CheckCircle2,
  ChevronDown,
  ChevronRight,
  Copy,
  Eye,
  EyeOff,
  FileJson,
  KeyRound,
  Link2,
  RefreshCw,
  Search,
  Sparkles,
  Trash2,
  Zap,
} from 'lucide-react'
import { apiGet, apiMutate, type ApiError } from '../../core'
import { currentSessionEpoch, isEpochCurrent, sessionEpoch } from '../../core/auth'
import { isImeComposing } from '../../lib/keyboard'
import { splitJackMarker } from './patchbay-model'
import { pushShellToast } from '../../shell/shell-state'
import { expectWireRecord } from '../../lib/wire-decode'
import {
  decodeDeclarationDocument,
  decodeDeclarationReceipt,
  type DeclarationDocument,
  type DeclarationReceipt,
} from '../runtime/addon-declaration'
import {
  requestEditedText,
  type WebhookIdentity,
  type WebhookProtocol,
} from '../runtime/addon-inputs'
import { buildAppsScriptExample } from './patchbay-apps-script'
import {
  buildSignalBridgeCommand,
  signalArgumentError,
  signalTransportForBinding,
  buildWebhookCurlExample,
  DEFAULT_STANDARD_TOLERANCE_SECONDS,
  fetchRemoteWebhookTargets,
  fetchWebhookTunnelStatus,
  fullEndpointUrl,
  generateBridgeToken,
  generateWebhookKey,
  isDynamicWebhookPackage,
  isLocalhostUrl,
  isSafeWebhookComponent,
  pokeInboundWebhook,
  pokeReceiptLabel,
  provisionInstallationWebhookKey,
  provisionKeeperWebhookKey,
  registerRemoteWebhook,
  SIGNAL_TRIGGER_CATEGORIES,
  SIGNAL_TRIGGER_TRANSPORTS,
  startWebhookTunnel,
  stopWebhookTunnel,
  validateWebhookDraft,
  validateWebhookKey,
  WEBHOOK_PROTOCOL_INFO,
  WEBHOOK_PROTOCOLS,
  matchesWebhookSource,
  webhookSelectionKey,
  webhookDefaults,
  webhookGuide,
  webhookTolerance,
  needsWebhookKey,
  uniqueWebhookName,
  freeWebhookPort,
  type PokeWebhookReceipt,
  type RemoteWebhookCredentialOption,
  type RemoteWebhookRegistrationReceipt,
  type RemoteWebhookTargets,
  type SignalTriggerCategory,
  type SignalTriggerKind,
  type WebhookDeclarationInventory,
  type WebhookInventoryRead,
  type WebhookSource,
  type WebhookTunnelProviderId,
  type WebhookTunnelStatus,
} from '../runtime/addon-webhooks'
import { fetchWebhookReceipt, type WebhookReceiptEvidence } from '../keepers/external-activity'
import { WebhookOutput } from '../keepers/connector-webhook-output'

const DECLARATION_PATH = '/api/v1/lane-addons/declaration'
const CATALOG_PATH = '/api/v1/lane-addons/package-catalog'
const CREATE_NEW_INSTALLATION = '__create_new__'

export type WizardCategory =
  | 'popular'
  | 'all'
  | 'http_webhook'
  | SignalTriggerCategory

export interface WizardCategoryMeta {
  readonly id: WizardCategory
  readonly label: string
}

export const WIZARD_CATEGORIES: readonly WizardCategoryMeta[] = [
  { id: 'popular', label: '인기 추천' },
  { id: 'all', label: '전체' },
  { id: 'http_webhook', label: 'HTTP 웹훅' },
  ...SIGNAL_TRIGGER_CATEGORIES.map((cat) => ({ id: cat as WizardCategory, label: cat })),
]

export interface WizardTriggerChoice {
  readonly id: string
  readonly source: 'webhook' | 'signal'
  readonly category: 'http_webhook' | SignalTriggerCategory
  readonly popular: boolean
  readonly label: string
  readonly shortLabel: string
  readonly summary: string
  readonly keywords: readonly string[]
  readonly defaultDirection: 'inbound' | 'outbound'
  readonly bidirectional: boolean
  readonly defaultProtocol: WebhookProtocol
  readonly defaultBindingId: string
  readonly defaultPort: string
  readonly signalKind?: SignalTriggerKind
  readonly argLabel?: string
  readonly argDefault?: string
  readonly setupSteps: readonly string[]
  /** Step 3 writes this sender's code in place of the curl test, while the token is still on screen. */
  readonly example?: 'apps_script'
}

const protocolChoices = WEBHOOK_PROTOCOLS.map((defaultProtocol): WizardTriggerChoice => {
  const info = WEBHOOK_PROTOCOL_INFO[defaultProtocol]
  const { id, label, shortLabel, summary, popular, defaultDirection, setupSteps } = info
  const defaults = webhookDefaults(defaultProtocol, defaultDirection)
  return {
    id, label, shortLabel, summary, popular, defaultDirection, setupSteps, defaultProtocol,
    source: 'webhook', category: 'http_webhook',
    keywords: [...info.keywords, ...info.providers, info.headerSpec],
    bidirectional: info.inboundSupported && info.outboundSupported,
    defaultBindingId: defaults.id, defaultPort: defaults.port,
  }
})

// A sender recipe shares the Bearer wire contract with token-based tools
// and supplies its own example, suggested port and delivery directions.
const HTTP_WEBHOOK_WIZARD_CHOICES: readonly WizardTriggerChoice[] = [
  ...protocolChoices,
  {
    id: 'wh-apps-script',
    source: 'webhook',
    category: 'http_webhook',
    popular: true,
    label: 'Google Apps Script · iPhone 단축어',
    shortLabel: 'Apps Script',
    summary: 'Google 계정마다 캘린더 변경과 새 메일을, 단축어 자동화는 그 순간을 보낸 계정과 함께 받습니다.',
    keywords: ['apps script', 'google', '구글', 'gmail', '메일', 'calendar', '캘린더', '일정', '단축어', 'shortcuts', 'iphone', '아이폰', '계정'],
    defaultDirection: 'inbound',
    bidirectional: false,
    defaultProtocol: 'bearer_v1',
    defaultBindingId: 'google-apps-script',
    defaultPort: 'script_event',
    setupSteps: [
      'Google 계정마다 script.google.com 에서 새 프로젝트를 만들고 아래 코드를 붙여 넣습니다. 계정 여러 개가 같은 코드와 토큰을 써도 account 로 구분됩니다.',
      'installTriggers 를 한 번 실행하고 권한을 허용합니다. 그 뒤로 캘린더가 바뀌거나 새 메일이 오면 이 주소로 보냅니다.',
      'Apps Script 와 iPhone 은 이 컴퓨터 밖에서 보냅니다. 위 수신 주소가 localhost 면 터널을 먼저 켜세요.',
      'iPhone 단축어는 URL의 콘텐츠 가져오기에서 방법 POST, 헤더 Authorization: Bearer <토큰>, 요청 본문 JSON 으로 같은 주소를 부릅니다.',
      '단축어 본문에는 id 를 넣고 값으로 현재 날짜(ISO 8601)를 고르세요. 본문이 매번 같으면 두 번째부터는 받지 않습니다.',
    ],
    example: 'apps_script',
  },
]


const POPULAR_SIGNALS = new Set<SignalTriggerKind>([
  'udp',
  'port_knock',
  'call_poke',
  'audio_freq',
  'cron_pulse',
  'bluetooth',
  'fs_watch',
  'git_watch',
  'stdin_pipe',
])

const SIGNAL_SETUP_STEPS: Readonly<Record<SignalTriggerKind, readonly string[]>> = {
  udp: [
    '아래 브리지 명령을 터미널에 붙여 넣어 UDP 리스너를 시작합니다 (Python 표준 라이브러리만 사용).',
    '`--send-udp` 또는 IoT 기기·Wake-on-LAN 패킷으로 신호 수신을 확인하세요.',
  ],
  port_knock: [
    '아래 브리지 명령을 터미널에서 실행하면 지정한 포트 시퀀스 노킹을 감시합니다.',
    '지정한 순서가 감지되면 브리지가 Patchbay에 신호를 보냅니다.',
  ],
  tcp: [
    '아래 브리지 명령을 실행하면 지정한 포트에서 줄바꿈 구분 TCP 메시지를 기다립니다.',
    '`--send-tcp` 또는 `nc`로 JSON·텍스트 한 줄을 보내 수신을 확인하세요.',
  ],
  unix: [
    '아래 브리지 명령을 실행하면 소유자 전용(0600) Unix 도메인 소켓 파일이 생성됩니다.',
    'git hook · Hammerspoon · 셸 스크립트에서 `--send-unix` 로 로컬 이벤트를 즉시 전달하세요.',
  ],
  net_presence: [
    '아래 브리지 명령을 실행하면 Wi-Fi SSID 전환 또는 지정 호스트의 온라인·오프라인 변화를 감지합니다.',
    'Wi-Fi 변경이나 사내 서버의 연결 상태가 바뀔 때 수신 기록을 확인하세요.',
  ],
  websocket: [
    '아래 브리지 명령을 실행하면 로컬 RFC 6455 WebSocket 서버가 열립니다.',
    'OBS · Home Assistant · 로컬 앱에서 `ws://...` 주소(Bearer 토큰 포함)로 메시지를 보내면 즉시 전달됩니다.',
  ],
  mqtt: [
    'Mosquitto·Home Assistant·Zigbee2MQTT 브로커 주소와 토픽(`home/#` 등)을 확인합니다.',
    '아래 브리지 명령을 실행하면 구독한 토픽의 메시지를 Patchbay로 보냅니다.',
  ],
  sse: [
    '구독할 SSE(`text/event-stream`) 주소를 확인한 뒤 아래 브리지 명령을 실행합니다.',
    '연결이 끊겨도 자동 재연결되며, 수신되는 이벤트마다 Patchbay 잭을 울립니다.',
  ],
  audio_freq: [
    '아래 브리지 명령을 실행하면 마이크 입력에서 지정 주파수(Hz)·DTMF·박수 피크를 실시간 분석합니다.',
    '음향 톤이나 초음파·DTMF 키패드 소리가 감지되면 브리지가 신호를 보냅니다.',
  ],
  osc: [
    '아래 브리지 명령을 실행하면 TouchOSC·Max/MSP·Ableton 등의 OSC 패킷을 수신합니다.',
    '컨트롤러 대상 IP/포트를 지정 주소로 맞추고 `/masc/...` 패킷을 보내세요.',
  ],
  midi: [
    '아래 브리지 명령을 실행하면 MIDI UDP / Apple RTP-MIDI Note·CC 신호를 수신합니다.',
    '패드·건반 입력이나 `--send-midi` 테스트 명령으로 수신을 확인하세요.',
  ],
  bluetooth: [
    '아래 브리지 명령을 실행하면 macOS/Linux 블루투스 기기 연결·해제 변화를 감시합니다.',
    'AirPods·키보드 등 지정 기기가 연결되거나 해제될 때 수신 기록을 확인하세요.',
  ],
  thunderbolt_usb: [
    '아래 브리지 명령을 실행하면 Thunderbolt 독·모니터·USB·YubiKey 탈착 이벤트를 감시합니다.',
    '기기를 꽂거나 뺄 때 Patchbay로 즉시 신호가 전달됩니다.',
  ],
  serial_uart: [
    'Arduino·ESP32·시리얼 장치 경로(`/dev/cu.usbmodem...`)와 보레이트를 확인합니다.',
    '아래 브리지 명령을 실행하면 시리얼 포트의 입력을 한 줄씩 Patchbay로 보냅니다.',
  ],
  fs_watch: [
    '감시할 폴더 경로(예: `./inbox`)를 확인하고 아래 브리지 명령을 실행합니다.',
    '폴더에 파일이 추가·수정·삭제되면 즉시 Patchbay 이벤트가 발생합니다.',
  ],
  call_poke: [
    '‘테스트 신호 보내기’를 누른 뒤 접수 결과와 Patchbay 케이블 통과 기록을 확인하세요.',
    'Apple 단축어·Siri·Twilio 전화/SMS와 연결하려면 아래 로컬 HTTP 브리지 명령을 실행하면 됩니다.',
  ],
  cron_pulse: [
    '아래 브리지 명령을 실행하면 지정한 크론 스케줄 또는 초 간격마다 규칙적으로 신호를 보냅니다.',
    '정기 브리핑이나 점검을 담당하는 Keeper에 케이블을 연결하세요.',
  ],
  git_watch: [
    'MASC 저장소 루트에서 실행하세요. 기본값 .은 MASC를 감시합니다. 다른 저장소는 절대 경로를 입력하세요.',
    '커밋·브랜치·태그 변경을 2초마다 확인해 연결된 Patchbay 잭으로 보냅니다.',
  ],
  stdin_pipe: [
    '아래 명령처럼 `tail -f` 나 서버 실행 출력을 파이프(`|`)로 연결하세요.',
    '정규식(예: `ERROR|FATAL`)과 일치하는 줄을 순서대로 보냅니다. 파이프는 묶음 실행과 별도로 실행하세요.',
  ],
  http_poll: [
    '감시할 웹·API·RSS URL을 지정하고 아래 명령을 실행하면 상태 코드(다운/복구)와 본문 SHA-256 변화를 추적합니다.',
    '사이트 장애나 피드 업데이트가 발생하자마자 Patchbay 잭이 울립니다.',
  ],
  process_watch: [
    '감시할 프로세스 이름(예: `dune`, `pytest`, `docker`, `ffmpeg`)을 넣고 아래 명령을 실행하세요.',
    '감시 중인 프로세스가 모두 종료되면 `all_exited: true` 신호를 보냅니다.',
  ],
  power_battery: [
    '아래 명령을 실행하면 macOS `pmset` / Linux `power_supply`로 전원 연결·해제와 저전력 임계치를 감시합니다.',
    '충전기 연결·해제나 배터리 저전력 시점에 자동으로 알림·백업 Keeper를 깨울 수 있습니다.',
  ],
}

export const WIZARD_TRIGGER_CHOICES: readonly WizardTriggerChoice[] = [
  ...HTTP_WEBHOOK_WIZARD_CHOICES,
  ...SIGNAL_TRIGGER_TRANSPORTS.map((tr): WizardTriggerChoice => ({
    id: `sig-${tr.id}`,
    source: 'signal',
    category: tr.category,
    popular: POPULAR_SIGNALS.has(tr.id),
    label: tr.label,
    shortLabel: tr.shortLabel,
    summary: tr.summary,
    keywords: [tr.id, tr.shortLabel, tr.category, ...tr.examples],
    defaultDirection: 'inbound',
    bidirectional: false,
    defaultProtocol: 'masc_v1',
    defaultBindingId: tr.defaultBindingId,
    defaultPort: tr.defaultPort,
    signalKind: tr.id,
    argLabel: tr.defaultArgLabel,
    argDefault: tr.defaultArgValue,
    setupSteps: SIGNAL_SETUP_STEPS[tr.id],
  })),
]

export function filterWizardTriggers(
  query: string,
  category: WizardCategory,
): readonly WizardTriggerChoice[] {
  const tokens = query
    .trim()
    .toLowerCase()
    .split(/\s+/)
    .filter(Boolean)
  const pool = tokens.length > 0 && category === 'popular'
    ? WIZARD_TRIGGER_CHOICES
    : category === 'all'
      ? WIZARD_TRIGGER_CHOICES
      : category === 'popular'
        ? WIZARD_TRIGGER_CHOICES.filter((c) => c.popular)
        : WIZARD_TRIGGER_CHOICES.filter((c) => c.category === category)
  if (tokens.length === 0) return pool
  // A category such as 오디오/MIDI can match several related devices.
  // Prefer names that match the search and retain catalog order within a group.
  const nameMatches = (choice: WizardTriggerChoice) => {
    const name = `${choice.label} ${choice.shortLabel}`.toLowerCase()
    return tokens.every(token => name.includes(token))
  }
  return pool.filter((choice) => {
    const haystack = [
      choice.label,
      choice.shortLabel,
      choice.summary,
      choice.category,
      choice.defaultProtocol,
      choice.source === 'webhook' ? '웹훅 Webhook' : '기기 시스템 컴퓨터 신호 브리지',
      choice.bidirectional ? '수신 발신' : choice.defaultDirection === 'outbound' ? '발신' : '수신',
      choice.signalKind ?? '',
      ...choice.keywords,
    ]
      .join(' ')
      .toLowerCase()
    return tokens.every((tok) => haystack.includes(tok))
  }).sort((a, b) => Number(nameMatches(b)) - Number(nameMatches(a)))
}

export type WizardWireOutcome =
  | { readonly state: 'saved'; readonly patchId?: string; readonly patchName: string; readonly patchEnabled: boolean; readonly fromJack: string; readonly toJack: string }
  | { readonly state: 'draft_added'; readonly patchId?: string; readonly patchName: string; readonly fromJack: string; readonly toJack: string }
  | {
      readonly state: 'already_wired'
      readonly patchId?: string
      readonly patchName: string
      readonly patchEnabled: boolean
      readonly unsavedDraft?: boolean
      readonly fromJack: string
      readonly toJack: string
    }
  | { readonly state: 'skipped'; readonly reason: string }
  | { readonly state: 'failed'; readonly message: string }

export interface WizardPatchActionTarget {
  readonly patchId?: string
  readonly fromJack: string
  readonly toJack: string
}

export type WizardPatchActionOutcome =
  | { readonly ok: true; readonly patchId?: string; readonly patchName: string; readonly patchEnabled: boolean }
  | { readonly ok: false; readonly message: string }

export interface WizardGroupOption {
  readonly id: string
  readonly name: string
}

export type WizardPatchTarget =
  | { readonly kind: 'loading' | 'unavailable' }
  | { readonly kind: 'create'; readonly id: string }
  | { readonly kind: 'saved' | 'draft'; readonly id: string; readonly name: string; readonly enabled: boolean }

function wiringLabel(patch: WizardPatchTarget): string {
  switch (patch.kind) {
    case 'loading': return '패치 목록 확인 중…'
    case 'unavailable': return '패치 확인 불가 · 나중에 직접 연결할 수 있습니다'
    case 'create': return `새 패치 ${patch.id} 생성 및 활성화`
    case 'saved':
    case 'draft': {
      const title = patch.name && patch.name !== patch.id ? `${patch.name} (${patch.id})` : patch.id
      return `${patch.kind === 'draft' ? '초안' : '패치'} ${title}${patch.enabled ? '' : ' · 꺼짐'}`
    }
  }
}

function sameWiringTarget(a?: WizardPatchTarget, b?: WizardPatchTarget): boolean {
  if (a === undefined || b === undefined) return a === b
  return a.kind === b.kind && 'id' in a && 'id' in b && a.id === b.id
    && (!('enabled' in a) || ('enabled' in b && a.enabled === b.enabled))
}

export interface PatchbayTriggerWizardProps {
  readonly declarations: readonly WebhookDeclarationInventory[]
  readonly loading?: boolean
  readonly preferredInstallationId?: string | null
  readonly initialChoiceId?: string
  readonly preferredKeeper?: string | null
  readonly keepers: readonly string[]
  readonly groups: readonly WizardGroupOption[]
  readonly wirePatch?: WizardPatchTarget
  readonly onSelectInstallation: (installationId: string) => void
  readonly inventoryRead?: WebhookInventoryRead
  readonly onRefreshAll: () => number | void
  readonly onWireCable?: (fromJack: string, toJack: string) => Promise<WizardWireOutcome>
  readonly onSaveDraftPatch?: (target: WizardPatchActionTarget) => Promise<WizardPatchActionOutcome>
  readonly onActivatePatch?: (target: WizardPatchActionTarget) => Promise<WizardPatchActionOutcome>
  readonly onSignalConfigured?: (installation: WebhookSource, binding: string, port: string, value: string) => void
  readonly onOpenAdvancedTab?: (tab: 'webhooks' | 'signals' | 'logs') => void
}

type TargetSelection =
  | { readonly kind: 'none' }
  | { readonly kind: 'keeper'; readonly name: string }
  | { readonly kind: 'group'; readonly id: string }

function groupLabel(group: WizardGroupOption): string {
  return group.name && group.name !== group.id ? `${group.name} (${group.id})` : group.id
}

type GroupInPort = 'dispatch_one' | 'broadcast'
type OutboundSourceEvent = 'turn_closed' | 'task_submitted' | 'all'

function credentialFailure(error: ApiError) {
  if (error.kind === 'aborted' || error.kind === 'epoch_stale') return 'ignore'
  if (error.retryable || error.status === 408 || error.status === 429) return 'retry'
  return error.kind === 'validation' ? 'edit' : 'reselect'
}

function credentialInputNotice(error: ApiError) {
  return error.status === 413
    ? '서명 키 등록 요청이 너무 큽니다. 키 길이를 확인해 주세요.'
    : '서명 키를 등록할 수 없습니다. 입력한 값을 확인해 주세요.'
}

// A read started before the save can still report the old revision. Once
// the post-save read lands, an old revision means a rollback, even if the
// client never saw the intervening version in the inventory.
function replacedBinding(props: PatchbayTriggerWizardProps, source: WebhookSource, previousKey: string | null, refreshId?: number) {
  const current = props.declarations.find(d => d.installationId === source.installationId)
  const fresh = refreshId !== undefined && props.inventoryRead !== undefined && props.inventoryRead.id >= refreshId
  if (!current) {
    if (props.inventoryRead?.complete === false) return false
    return fresh || (!props.loading && previousKey !== null)
  }
  const key = webhookSelectionKey(current)
  return key !== webhookSelectionKey(source) && (fresh || key !== previousKey)
}

interface WizardCompletion extends WebhookSource {
  readonly previousKey: string | null
  readonly refreshId?: number
  readonly createdEpoch: number
  readonly choice: WizardTriggerChoice
  readonly direction: 'inbound' | 'outbound'
  readonly protocol: WebhookProtocol
  readonly runId: string
  readonly bindingId: string
  readonly port: string
  readonly patchbayJack: string
  readonly endpointPath: string | null
  readonly destination: string | null
  readonly toleranceSeconds: number | null
  readonly signalArg: string
  readonly identity: WebhookIdentity
  readonly keyProvisioned: boolean
  readonly providerKeyPending: boolean
  readonly keyCanRetry: boolean
  readonly keyError: string | null
  readonly wireOutcome: WizardWireOutcome
}

function tomlBasicString(value: string): string {
  return JSON.stringify(value)
}

function remoteCredKeyOf(cred: RemoteWebhookCredentialOption): string {
  return cred.kind === 'repositories_token' ? 'repositories_token' : `keeper:${cred.keeper ?? ''}`
}

function buildFreshDeclarationToml(input: {
  readonly id: string
  readonly runId: string
  readonly manifestPath: string
}): string {
  return [
    `id = ${tomlBasicString(input.id.trim())}`,
    `run_id = ${tomlBasicString(input.runId.trim() || 'default')}`,
    `manifest_path = ${tomlBasicString(input.manifestPath.trim())}`,
    'enabled = true',
    'operator_authority = true',
    '',
    '[binding]',
    'sources = []',
    '',
  ].join('\n')
}

function extractCatalogManifests(raw: unknown): { readonly webhook: string | null; readonly signalTriggers: string | null } {
  let webhook: string | null = null
  let signalTriggers: string | null = null
  const rec = expectWireRecord(raw, `GET ${CATALOG_PATH}`)
  if (!Array.isArray(rec.entries)) return { webhook, signalTriggers }
  for (const entry of rec.entries) {
    if (typeof entry !== 'object' || entry === null) continue
    const item = entry as Record<string, unknown>
    if (item.kind !== 'package' || typeof item.manifest_path !== 'string') continue
    if (item.id === 'webhook' && webhook === null) webhook = item.manifest_path
    if (item.id === 'signal-triggers' && signalTriggers === null) signalTriggers = item.manifest_path
  }
  return { webhook, signalTriggers }
}

function uniqueId(base: string, existing: ReadonlySet<string>): string {
  return uniqueWebhookName(base, existing, '-')
}

// An ambiguous match must not silently attach to the first installation
// returned by the server. Never assume a private or disabled module is shared.
function suggestedInstallation(
  candidates: readonly WebhookDeclarationInventory[],
  choice: WizardTriggerChoice,
  preferred?: string | null,
): WebhookDeclarationInventory | undefined {
  const shared = candidates.filter(d => d.bindings.every(b => b.identity.kind === 'installation'))
  if (preferred) return shared.find(d => d.installationId === preferred)
  const ready = shared.filter(d => d.enabled && d.operatorAuthority)
  const packageId = choice.source === 'signal' ? 'signal-triggers' : 'webhook'
  const matches = ready.filter(d => d.packageId === packageId)
  const only = matches.length === 1 ? matches[0] : ready.length === 1 ? ready[0] : undefined
  // The Signal Hub recovers a device's transport from its canonical port.
  // Without an explicit installation, offer a separate module instead of
  // routing a new device down another binding's cable.
  if (choice.source === 'signal' && only?.bindings.some(b => b.direction === 'inbound' && b.port === choice.defaultPort)) {
    return undefined
  }
  return only
}

function unavailableInstallationNotice(candidates: readonly WebhookDeclarationInventory[], requestedId: string): string {
  const isPrivate = candidates.find(d => d.installationId === requestedId)?.bindings.some(b => b.identity.kind === 'keeper')
  return isPrivate
    ? `요청한 모듈(${requestedId})은 Keeper 전용입니다. 새 모듈을 선택했습니다.`
    : `연결 가능한 목록에서 요청한 모듈(${requestedId})을 찾을 수 없습니다. 새 모듈을 선택했습니다.`
}

function defaultTargetFromProps(
  keepers: readonly string[],
  groups: readonly WizardGroupOption[],
  preferredKeeper?: string | null,
): TargetSelection {
  if (preferredKeeper) {
    return { kind: 'keeper', name: preferredKeeper }
  }
  if (keepers.length + groups.length !== 1) return { kind: 'none' }
  if (keepers.length > 0) return { kind: 'keeper', name: keepers[0]! }
  if (groups.length > 0) return { kind: 'group', id: groups[0]!.id }
  return { kind: 'none' }
}

function isUrlTokenOutbound(direction: 'inbound' | 'outbound', protocol: WebhookProtocol): boolean {
  return direction === 'outbound' && WEBHOOK_PROTOCOL_INFO[protocol].urlToken
}

function computePlannedJacks(params: {
  readonly direction: 'inbound' | 'outbound'
  readonly runId: string
  readonly installationId: string
  readonly port: string
  readonly target: TargetSelection
  readonly groupInPort: GroupInPort
  readonly outboundEvent: OutboundSourceEvent
}): { readonly fromJack: string; readonly toJack: string } | null {
  if (params.target.kind === 'none') return null
  if (params.direction === 'inbound') {
    const fromJack = `addon:${params.runId}/${params.installationId}.out.${params.port}`
    const toJack = params.target.kind === 'keeper'
      ? `keeper:${params.target.name}.in.inbox`
      : `group:${params.target.id}.in.${params.groupInPort}`
    return { fromJack, toJack }
  }
  const fromJack = params.target.kind === 'keeper'
    ? `keeper:${params.target.name}.out.${params.outboundEvent}`
    : `group:${params.target.id}.out.${params.outboundEvent}`
  const toJack = `addon:${params.runId}/${params.installationId}.in.act:${params.port}`
  return { fromJack, toJack }
}

function shellSingleQuote(value: string): string {
  return `'${value.replace(/[\x00-\x1f\x7f]/g, '').replace(/'/g, "'\\''")}'`
}

async function copyText(label: string, text: string): Promise<void> {
  try {
    if (typeof navigator !== 'undefined' && navigator.clipboard?.writeText) {
      await navigator.clipboard.writeText(text)
      pushShellToast(`${label} 복사됨`, 'success')
      return
    }
  } catch {
    // Fall through to toast below.
  }
  pushShellToast('클립보드에 복사하지 못했습니다. 직접 선택해 복사해 주세요.', 'info')
}

export function PatchbayTriggerWizard(props: PatchbayTriggerWizardProps) {
  const { declarations, keepers, groups, wirePatch, onOpenAdvancedTab } = props

  // Always invoke the latest parent callbacks across multi-step awaits.
  const wireRef = useRef(props)
  wireRef.current = props
  const onSelectInstallationRef = useRef(props.onSelectInstallation)
  onSelectInstallationRef.current = props.onSelectInstallation
  const onRefreshAllRef = useRef(props.onRefreshAll)
  onRefreshAllRef.current = props.onRefreshAll

  const dynamicDecls = useMemo(() => {
    const rank = (d: WebhookDeclarationInventory) =>
      d.packageId === 'signal-triggers' ? 0 : d.packageId === 'webhook' ? 1 : 2
    return declarations
      .filter((d) => d.allowDynamicPorts)
      .slice()
      .sort((a, b) => rank(a) - rank(b))
  }, [declarations])

  const [step, setStep] = useState<1 | 2 | 3>(1)
  const [searchQuery, setSearchQuery] = useState('')
  const [category, setCategory] = useState<WizardCategory>('popular')
  const [selectedChoice, setSelectedChoice] = useState<WizardTriggerChoice | null>(null)

  // Step 2 form state
  const [direction, setDirection] = useState<'inbound' | 'outbound'>('inbound')
  const [protocol, setProtocol] = useState<WebhookProtocol>('masc_v1')
  const [target, setTarget] = useState<TargetSelection>(() => defaultTargetFromProps(keepers, groups, props.preferredKeeper))
  const [userPickedTarget, setUserPickedTarget] = useState(false)
  const [targetQuery, setTargetQuery] = useState('')
  const [groupInPort, setGroupInPort] = useState<GroupInPort>('dispatch_one')
  const [outboundEvent, setOutboundEvent] = useState<OutboundSourceEvent>('turn_closed')
  const [signalArg, setSignalArg] = useState('')
  const [destination, setDestination] = useState('')
  const [ephemeralSecret, setEphemeralSecret] = useState('')
  const [customSender, setCustomSender] = useState(false)
  const [secretProvided, setSecretProvided] = useState(false)
  const generateSecret = (protocol: WebhookProtocol) => {
    setSecretProvided(false)
    setEphemeralSecret(generateWebhookKey(protocol))
  }
  const enterSecret = (e: SyntheticEvent) => {
    setSecretProvided(true)
    setEphemeralSecret((e.currentTarget as HTMLInputElement).value)
  }
  const [ephemeralBridgeToken, setEphemeralBridgeToken] = useState('')
  const [showSecret, setShowSecret] = useState(false)
  const [advancedOpen, setAdvancedOpen] = useState(false)
  const [selection, setSelection] = useState<{ id: string; key: string | null }>({ id: CREATE_NEW_INSTALLATION, key: null })
  const targetInstallId = selection.id
  const setTargetInstallId = useCallback((id: string) => {
    const source = dynamicDecls.find(row => row.installationId === id)
    setSelection({ id, key: source ? webhookSelectionKey(source) : null })
  }, [dynamicDecls])
  const [pendingInstallation, setPendingInstallation] = useState<{ requestedId: string | null } | null>(null)
  const [installReconcileNotice, setInstallReconcileNotice] = useState<string | null>(null)
  const [bindingId, setBindingId] = useState('')
  const [portName, setPortName] = useState('')
  const [toleranceText, setToleranceText] = useState(String(DEFAULT_STANDARD_TOLERANCE_SECONDS))
  const [identityKind, setIdentityKind] = useState<'installation' | 'keeper'>('installation')
  const [identityKeeper, setIdentityKeeper] = useState('')

  // Submit & Step 3 state
  const [busyStage, setBusyStage] = useState<string | null>(null)
  const [quickConnectChoiceId, setQuickConnectChoiceId] = useState<string | null>(null)
  const [formError, setFormError] = useState<string | null>(null)
  const [completion, setCompletion] = useState<WizardCompletion | null>(null)
  const [fillSecretInCmd, setFillSecretInCmd] = useState(false)
  const [replaceSecretOpen, setReplaceSecretOpen] = useState(false)
  const [replaceSecretInput, setReplaceSecretInput] = useState('')
  const [replaceSecretVisible, setReplaceSecretVisible] = useState(false)
  const [replaceSecretBusy, setReplaceSecretBusy] = useState(false)
  const [replaceSecretError, setReplaceSecretError] = useState<string | null>(null)
  const [patchActionBusy, setPatchActionBusy] = useState(false)
  const [patchActionError, setPatchActionError] = useState<string | null>(null)
  const [pokeBusy, setPokeBusy] = useState(false)
  const [pokeReceipt, setPokeReceipt] = useState<PokeWebhookReceipt | null>(null)
  const [pokeError, setPokeError] = useState<string | null>(null)
  const [pokeEvidenceBusy, setPokeEvidenceBusy] = useState(false)
  const [pokeEvidence, setPokeEvidence] = useState<WebhookReceiptEvidence | null>(null)
  const [pokeEvidenceError, setPokeEvidenceError] = useState<string | null>(null)
  const [retryKeyBusy, setRetryKeyBusy] = useState(false)
  const [tunnelStatus, setTunnelStatus] = useState<WebhookTunnelStatus | null>(null)
  const [tunnelLoading, setTunnelLoading] = useState(false)
  const [tunnelBusy, setTunnelBusy] = useState(false)
  const [tunnelError, setTunnelError] = useState<string | null>(null)
  const [tunnelLegacyUnsupported, setTunnelLegacyUnsupported] = useState(false)
  const [tunnelProvider, setTunnelProvider] = useState<WebhookTunnelProviderId>('cloudflared')
  const [remoteTargets, setRemoteTargets] = useState<RemoteWebhookTargets | null>(null)
  const [remoteLoading, setRemoteLoading] = useState(false)
  const [remoteLegacyUnsupported, setRemoteLegacyUnsupported] = useState(false)
  const [remoteLoadError, setRemoteLoadError] = useState<string | null>(null)
  const [remoteCredKey, setRemoteCredKey] = useState('')
  const [remoteRepoSlug, setRemoteRepoSlug] = useState('')
  const [remoteAllPublicTeams, setRemoteAllPublicTeams] = useState(true)
  const [remoteTeamId, setRemoteTeamId] = useState('')
  const [remoteEvents, setRemoteEvents] = useState<readonly string[]>([])
  const [remoteBusy, setRemoteBusy] = useState(false)
  const [remoteError, setRemoteError] = useState<string | null>(null)
  const [remoteReceipt, setRemoteReceipt] = useState<
    (RemoteWebhookRegistrationReceipt & { readonly requestKey: string }) | null
  >(null)

  const epoch = sessionEpoch.value
  const lastEpochRef = useRef(epoch)
  const mountedRef = useRef(true)
  const submitInFlightRef = useRef(false)
  const submitGenRef = useRef(0)
  const pokeInFlightRef = useRef(false)
  const pokeGenRef = useRef(0)
  const pokeEvidenceAbortRef = useRef<AbortController | null>(null)
  const pokeEvidenceGenRef = useRef(0)
  const credentialWriteInFlightRef = useRef(false)
  const credentialWriteGenRef = useRef(0)
  const patchActionInFlightRef = useRef(false)
  const patchActionGenRef = useRef(0)
  const tunnelAbortRef = useRef<AbortController | null>(null)
  const tunnelFetchGenRef = useRef(0)
  const tunnelMutInFlightRef = useRef(false)
  const tunnelMutGenRef = useRef(0)
  const remoteAbortRef = useRef<AbortController | null>(null)
  const remoteLoadGenRef = useRef(0)
  const remoteSubmitInFlightRef = useRef(false)
  const remoteSubmitGenRef = useRef(0)
  const lastAppliedPreferredKeeperRef = useRef<string | null>(
    props.preferredKeeper ?? null,
  )

  const clearTransientFields = useCallback(() => {
    setEphemeralSecret('')
    setEphemeralBridgeToken('')
    setDestination('')
    setShowSecret(false)
    setFillSecretInCmd(false)
    setReplaceSecretInput('')
    setReplaceSecretVisible(false)
    setReplaceSecretError(null)
  }, [])

  const resetWizardRef = useRef<() => void>(() => {})
  resetWizardRef.current = () => {
    pokeEvidenceAbortRef.current?.abort()
    tunnelAbortRef.current?.abort()
    remoteAbortRef.current?.abort()
    submitGenRef.current += 1
    pokeGenRef.current += 1
    pokeEvidenceGenRef.current += 1
    credentialWriteGenRef.current += 1
    patchActionGenRef.current += 1
    tunnelFetchGenRef.current += 1
    tunnelMutGenRef.current += 1
    remoteLoadGenRef.current += 1
    remoteSubmitGenRef.current += 1
    submitInFlightRef.current = false
    pokeInFlightRef.current = false
    credentialWriteInFlightRef.current = false
    patchActionInFlightRef.current = false
    tunnelMutInFlightRef.current = false
    remoteSubmitInFlightRef.current = false
    setBusyStage(null)
    setQuickConnectChoiceId(null)
    setPokeBusy(false)
    setPokeEvidenceBusy(false)
    setPokeEvidence(null)
    setPokeEvidenceError(null)
    setRetryKeyBusy(false)
    setReplaceSecretBusy(false)
    setReplaceSecretOpen(false)
    setPatchActionBusy(false)
    setPatchActionError(null)
    setTunnelStatus(null)
    setTunnelLoading(false)
    setTunnelBusy(false)
    setTunnelError(null)
    setTunnelLegacyUnsupported(false)
    setRemoteTargets(null)
    setRemoteLoading(false)
    setRemoteLegacyUnsupported(false)
    setRemoteLoadError(null)
    setRemoteCredKey('')
    setRemoteRepoSlug('')
    setRemoteAllPublicTeams(true)
    setRemoteTeamId('')
    setRemoteEvents([])
    setRemoteBusy(false)
    setRemoteError(null)
    setRemoteReceipt(null)
    clearTransientFields()
    setSelectedChoice(null)
    setSearchQuery('')
    setTargetQuery('')
    setSignalArg('')
    setAdvancedOpen(false)
    setUserPickedTarget(false)
    lastAppliedPreferredKeeperRef.current = props.preferredKeeper ?? null
    setTarget(defaultTargetFromProps(keepers, groups, props.preferredKeeper))
    setPendingInstallation(null)
    setInstallReconcileNotice(null)
    setFormError(null)
    setCompletion(null)
    setPokeReceipt(null)
    setPokeError(null)
    setStep(1)
  }

  useEffect(() => {
    const preferred = props.preferredKeeper ?? null
    if (preferred !== lastAppliedPreferredKeeperRef.current) {
      lastAppliedPreferredKeeperRef.current = preferred
      if (preferred) {
        setTarget({ kind: 'keeper', name: preferred })
        setUserPickedTarget(false)
        return
      }
    }
    // A roster refresh can fill an empty default. Keep explicit selections,
    // including "connect later", until the operator picks another target.
    if (!userPickedTarget && target.kind === 'none' && keepers.length + groups.length === 1) {
      setTarget(defaultTargetFromProps(keepers, groups, preferred))
    }
  }, [props.preferredKeeper, keepers, groups, userPickedTarget, target.kind])

  useEffect(() => {
    mountedRef.current = true
    window.addEventListener('pagehide', clearTransientFields)
    return () => {
      mountedRef.current = false
      pokeEvidenceAbortRef.current?.abort()
      tunnelAbortRef.current?.abort()
      remoteAbortRef.current?.abort()
      submitInFlightRef.current = false
      pokeInFlightRef.current = false
      credentialWriteInFlightRef.current = false
      patchActionInFlightRef.current = false
      tunnelMutInFlightRef.current = false
      remoteSubmitInFlightRef.current = false
      submitGenRef.current += 1
      pokeGenRef.current += 1
      pokeEvidenceGenRef.current += 1
      credentialWriteGenRef.current += 1
      patchActionGenRef.current += 1
      tunnelFetchGenRef.current += 1
      tunnelMutGenRef.current += 1
      remoteLoadGenRef.current += 1
      remoteSubmitGenRef.current += 1
      window.removeEventListener('pagehide', clearTransientFields)
      clearTransientFields()
    }
  }, [clearTransientFields])

  useEffect(() => {
    const handleEpochAdvance = (nextEpoch: number) => {
      if (lastEpochRef.current === nextEpoch) return
      lastEpochRef.current = nextEpoch
      resetWizardRef.current()
    }
    handleEpochAdvance(epoch)
    return sessionEpoch.subscribe(handleEpochAdvance)
  }, [epoch])

  const invalidateBinding = (notice = '연결 설정이나 권한이 바뀌었습니다. 저장된 모듈을 확인하고 다시 선택해 주세요.', refresh = true) => {
    resetWizardRef.current()
    setInstallReconcileNotice(notice)
    if (refresh) onRefreshAllRef.current()
  }
  const checkCompletedBinding = useEffectEvent(() => {
    if (!completion) return
    if (replacedBinding(props, completion, completion.previousKey, completion.refreshId)) {
      invalidateBinding(undefined, false)
      return
    }
    const current = declarations.find(d => d.installationId === completion.installationId)
    if (current && webhookSelectionKey(current) === webhookSelectionKey(completion)
      && completion.previousKey !== webhookSelectionKey(current)) {
      setCompletion({ ...completion, previousKey: webhookSelectionKey(current) })
    }
  })
  useEffect(() => {
    if (step === 3) checkCompletedBinding()
  }, [step, declarations, props.loading, props.inventoryRead])

  const refreshTunnelStatus = useCallback(async (preserveError = false) => {
    tunnelAbortRef.current?.abort()
    const ctrl = new AbortController()
    tunnelAbortRef.current = ctrl
    const startEpoch = currentSessionEpoch()
    const gen = ++tunnelFetchGenRef.current
    setTunnelLoading(true)
    if (!preserveError) setTunnelError(null)
    try {
      const res = await fetchWebhookTunnelStatus(ctrl.signal)
      if (!mountedRef.current || ctrl.signal.aborted || !isEpochCurrent(startEpoch) || tunnelFetchGenRef.current !== gen) {
        return
      }
      if (!res.ok) {
        if (res.error.status === 404) {
          setTunnelLegacyUnsupported(true)
          setTunnelStatus(null)
          return
        }
        setTunnelError(res.error.message)
        return
      }
      setTunnelLegacyUnsupported(false)
      setTunnelStatus(res.value)
      if (res.value.provider !== null) {
        setTunnelProvider(res.value.provider)
      } else {
        const installed = res.value.availableProviders.find((p) => p.installed)
        if (installed !== undefined) {
          setTunnelProvider((cur) => {
            const curInstalled = res.value.availableProviders.some((p) => p.id === cur && p.installed)
            return curInstalled ? cur : installed.id
          })
        }
      }
    } finally {
      if (mountedRef.current && tunnelFetchGenRef.current === gen) {
        setTunnelLoading(false)
      }
    }
  }, [])

  const shouldCheckTunnel =
    step === 3
    && completion !== null
    && completion.direction === 'inbound'
    && completion.choice.source === 'webhook'

  useEffect(() => {
    if (!shouldCheckTunnel) {
      tunnelAbortRef.current?.abort()
      setTunnelLoading(false)
      return
    }
    void refreshTunnelStatus()
    return () => {
      tunnelAbortRef.current?.abort()
      setTunnelLoading(false)
    }
  }, [shouldCheckTunnel, completion?.bindingId, completion?.installationId, refreshTunnelStatus])

  const handleStartTunnel = async (explicitProvider?: WebhookTunnelProviderId) => {
    if (tunnelMutInFlightRef.current || tunnelBusy) return
    tunnelAbortRef.current?.abort()
    tunnelFetchGenRef.current += 1
    setTunnelLoading(false)
    const startEpoch = currentSessionEpoch()
    const gen = ++tunnelMutGenRef.current
    tunnelMutInFlightRef.current = true
    setTunnelBusy(true)
    setTunnelError(null)
    try {
      const chosen = explicitProvider ?? tunnelProvider
      const res = await startWebhookTunnel(chosen)
      if (!mountedRef.current || !isEpochCurrent(startEpoch) || tunnelMutGenRef.current !== gen) return
      if (!res.ok) {
        if (res.error.status === 404) {
          setTunnelLegacyUnsupported(true)
          return
        }
        setTunnelError(res.error.message)
        void refreshTunnelStatus(true)
        return
      }
      setTunnelLegacyUnsupported(false)
      setTunnelStatus(res.value)
      if (res.value.provider !== null) setTunnelProvider(res.value.provider)
      if (res.value.publicOrigin !== null) {
        pushShellToast(`공개 HTTPS 터널을 열었습니다: ${res.value.publicOrigin}`, 'success')
      }
    } finally {
      if (tunnelMutGenRef.current === gen) {
        tunnelMutInFlightRef.current = false
        if (mountedRef.current) setTunnelBusy(false)
      }
    }
  }

  const handleStopTunnel = async () => {
    if (tunnelMutInFlightRef.current || tunnelBusy) return
    tunnelAbortRef.current?.abort()
    tunnelFetchGenRef.current += 1
    setTunnelLoading(false)
    const startEpoch = currentSessionEpoch()
    const gen = ++tunnelMutGenRef.current
    tunnelMutInFlightRef.current = true
    setTunnelBusy(true)
    setTunnelError(null)
    try {
      const res = await stopWebhookTunnel()
      if (!mountedRef.current || !isEpochCurrent(startEpoch) || tunnelMutGenRef.current !== gen) return
      if (!res.ok) {
        setTunnelError(res.error.message)
        void refreshTunnelStatus(true)
        return
      }
      setTunnelStatus(res.value)
      pushShellToast('공개 HTTPS 터널을 닫았습니다.', 'info')
    } finally {
      if (tunnelMutGenRef.current === gen) {
        tunnelMutInFlightRef.current = false
        if (mountedRef.current) setTunnelBusy(false)
      }
    }
  }

  const loadRemoteTargets = useCallback(async (protocol: WebhookProtocol, linearKeeper?: string | null) => {
    remoteAbortRef.current?.abort()
    const ctrl = new AbortController()
    remoteAbortRef.current = ctrl
    const startEpoch = currentSessionEpoch()
    const gen = ++remoteLoadGenRef.current
    setRemoteLoading(true)
    setRemoteLoadError(null)
    if (linearKeeper) {
      // Team IDs belong to the selected Keeper's workspace.
      setRemoteTargets((current) => current ? { ...current, teams: [], teamsError: null } : null)
      setRemoteTeamId('')
    }
    try {
      const res = await fetchRemoteWebhookTargets(protocol, {
        keeper: linearKeeper ?? undefined,
        signal: ctrl.signal,
      })
      if (!mountedRef.current || ctrl.signal.aborted || !isEpochCurrent(startEpoch) || remoteLoadGenRef.current !== gen) {
        return
      }
      if (!res.ok) {
        if (res.error.status === 404) {
          setRemoteLegacyUnsupported(true)
          setRemoteTargets(null)
          return
        }
        setRemoteLoadError(res.error.message)
        return
      }
      setRemoteLegacyUnsupported(false)
      setRemoteTargets(res.value)
      setRemoteCredKey((cur) => {
        if (cur !== '' && res.value.credentials.some((c) => remoteCredKeyOf(c) === cur)) return cur
        const first = res.value.credentials[0]
        return first ? remoteCredKeyOf(first) : ''
      })
      if (res.value.provider === 'github') {
        setRemoteRepoSlug((cur) => {
          if (cur.trim() !== '') return cur
          return res.value.repositories[0]?.slug ?? ''
        })
      }
      if (res.value.provider === 'linear') {
        setRemoteTeamId((cur) => res.value.teams.some((team) => team.id === cur) ? cur : '')
      }
      setRemoteEvents((cur) => {
        const valid = cur.filter((ev) => res.value.availableEvents.includes(ev))
        return valid.length > 0 ? valid : res.value.defaultEvents
      })
    } finally {
      if (mountedRef.current && remoteLoadGenRef.current === gen) {
        setRemoteLoading(false)
      }
    }
  }, [])

  const supportsRemoteAutoRegister =
    step === 3
    && completion !== null
    && completion.direction === 'inbound'
    && completion.choice.source === 'webhook'
    && completion.keyProvisioned
    && (completion.protocol === 'github_v1' || completion.protocol === 'linear_v1')

  useEffect(() => {
    if (!supportsRemoteAutoRegister || completion === null) {
      remoteAbortRef.current?.abort()
      setRemoteLoading(false)
      return
    }
    setRemoteTargets(null)
    setRemoteLoadError(null)
    setRemoteCredKey('')
    setRemoteReceipt(null)
    setRemoteError(null)
    setRemoteRepoSlug('')
    setRemoteAllPublicTeams(true)
    setRemoteTeamId('')
    setRemoteEvents([])
    void loadRemoteTargets(completion.protocol)
    return () => {
      remoteAbortRef.current?.abort()
      setRemoteLoading(false)
    }
  }, [supportsRemoteAutoRegister, completion?.installationId, completion?.bindingId, completion?.protocol, loadRemoteTargets])

  const handleToggleRemoteEvent = (ev: string) => {
    setRemoteError(null)
    setRemoteEvents((cur) => {
      if (cur.includes(ev)) {
        return cur.length > 1 ? cur.filter((item) => item !== ev) : cur
      }
      return [...cur, ev]
    })
  }

  const registrationOrigin = tunnelStatus !== null
    ? tunnelStatus.effectivePublicOrigin
    : remoteTargets?.publicOrigin ?? null
  const remoteRequestKey = JSON.stringify([
    registrationOrigin,
    remoteTargets?.provider === 'github' ? remoteRepoSlug.trim().toLowerCase() : remoteCredKey,
    remoteAllPublicTeams ? null : remoteTeamId,
    [...remoteEvents].sort(),
  ])
  const sameRegistration = remoteReceipt?.requestKey === remoteRequestKey
  // These writes use the same binding. Check the refs in handlers too,
  // since two form submits can arrive before React disables the controls.
  const bindingWriteBusy = remoteBusy || replaceSecretBusy || retryKeyBusy
  const bindingWriteInFlight = () =>
    remoteSubmitInFlightRef.current || credentialWriteInFlightRef.current
  const canSubmitRemote = remoteTargets !== null && remoteTargets.supported
    && registrationOrigin !== null && remoteTargets.credentials.length > 0
    && !sameRegistration && !remoteLoading && !bindingWriteBusy && !tunnelBusy
    && remoteLoadError === null
    && (remoteTargets.provider === 'github'
      ? /^[^/\s]+\/[^/\s]+$/.test(remoteRepoSlug.trim())
      : remoteAllPublicTeams || remoteTargets.teams.some((team) => team.id === remoteTeamId))

  const handleSubmitRemoteRegister = async (event: SyntheticEvent) => {
    event.preventDefault()
    if (
      completion === null
      || remoteTargets === null
      || !completion.keyProvisioned
      || !isEpochCurrent(completion.createdEpoch)
      || !canSubmitRemote
      || bindingWriteInFlight()
      || tunnelMutInFlightRef.current
    ) return
    const selectedCred = remoteTargets.credentials.find((c) => remoteCredKeyOf(c) === remoteCredKey) ?? null
    if (selectedCred === null) {
      setRemoteError('사용할 인증 자격 증명을 선택해 주세요.')
      return
    }
    const startEpoch = completion.createdEpoch
    const gen = ++remoteSubmitGenRef.current
    remoteSubmitInFlightRef.current = true
    setRemoteBusy(true)
    setRemoteError(null)
    try {
      const res =
        remoteTargets.provider === 'github'
          ? await registerRemoteWebhook({
              provider: 'github',
              installationId: completion.installationId,
              bindingId: completion.bindingId,
              expectedSourceRevision: completion.sourceRevision,
              repoSlug: remoteRepoSlug.trim(),
              credentialKind: selectedCred.kind,
              credentialKeeper: selectedCred.keeper,
              events: remoteEvents.length > 0 ? remoteEvents : remoteTargets.defaultEvents,
            })
          : await registerRemoteWebhook({
              provider: 'linear',
              installationId: completion.installationId,
              bindingId: completion.bindingId,
              expectedSourceRevision: completion.sourceRevision,
              credentialKeeper: selectedCred.keeper ?? '',
              ...(remoteAllPublicTeams
                ? { allPublicTeams: true as const }
                : { allPublicTeams: false as const, teamId: remoteTeamId }),
              resourceTypes: remoteEvents.length > 0 ? remoteEvents : remoteTargets.defaultEvents,
              label: `MASC (${completion.installationId}/${completion.bindingId})`,
            })
      if (!mountedRef.current || !isEpochCurrent(startEpoch) || remoteSubmitGenRef.current !== gen) return
      if (!res.ok) {
        if (res.error.kind === 'aborted' || res.error.kind === 'epoch_stale') return
        if (res.error.code === 'declaration_changed') return invalidateBinding()
        setRemoteError(res.error.message)
        if (res.error.status === 409 || res.error.kind === 'conflict_cas') {
          onRefreshAllRef.current()
        }
        return
      }
      setRemoteReceipt({ ...res.value, requestKey: remoteRequestKey })
      if (completion.protocol === 'linear_v1' && res.value.provider === 'linear') {
        // Linear installs the provisioned key during automatic registration.
        setCompletion(cur => cur !== null && cur.createdEpoch === completion.createdEpoch
          && cur.installationId === completion.installationId && cur.bindingId === completion.bindingId
          ? { ...cur, providerKeyPending: false } : cur)
        setReplaceSecretOpen(false)
        setReplaceSecretInput('')
        setReplaceSecretVisible(false)
      }
      pushShellToast(
        res.value.active
          ? `${res.value.targetLabel}에 Webhook #${res.value.remoteId} 등록 완료`
          : `${res.value.targetLabel}의 Webhook #${res.value.remoteId}이 비활성 상태입니다.`,
        res.value.active ? 'success' : 'warning',
      )
    } finally {
      if (remoteSubmitGenRef.current === gen) {
        remoteSubmitInFlightRef.current = false
        if (mountedRef.current) setRemoteBusy(false)
      }
    }
  }

  const newInstallationSecrets = (choice: WizardTriggerChoice, proto: WebhookProtocol) => {
    clearTransientFields()
    generateSecret(proto)
    setSignalArg(choice.argDefault ?? '')
    if (choice.signalKind === 'websocket' || choice.signalKind === 'call_poke') {
      setEphemeralBridgeToken(generateBridgeToken())
    }
  }
  const clearRemovedInstallation = useEffectEvent(() => {
    if (selectedChoice) newInstallationSecrets(selectedChoice, protocol)
  })

  // Reconcile if the selected installation disappears while the user is on Step 2,
  // or if declarations finish loading after a cold deep-link started on CREATE_NEW_INSTALLATION.
  useEffect(() => {
    if (step !== 2 || selectedChoice === null || busyStage !== null) return
    if (targetInstallId === CREATE_NEW_INSTALLATION) {
      if (pendingInstallation && !props.loading) {
        setPendingInstallation(null)
        const { requestedId } = pendingInstallation
        const best = suggestedInstallation(dynamicDecls, selectedChoice, requestedId)
        if (best !== undefined) {
          setTargetInstallId(best.installationId)
          setInstallReconcileNotice(null)
          const existingIds = new Set(best.bindings.map((b) => b.id))
          setBindingId((cur) => (cur === '' || existingIds.has(cur) ? uniqueId(cur || selectedChoice.defaultBindingId, existingIds) : cur))
          setPortName(cur => selectedChoice.source === 'signal'
            ? selectedChoice.defaultPort : freeWebhookPort(cur || selectedChoice.defaultPort, direction, best.bindings))
          setIdentityKind('installation')
        } else if (requestedId) {
          setInstallReconcileNotice(unavailableInstallationNotice(dynamicDecls, requestedId))
        }
      }
      return
    }
    if (!props.loading && !dynamicDecls.some((d) => d.installationId === targetInstallId)) {
      if (props.inventoryRead?.complete === false) {
        resetWizardRef.current()
        setInstallReconcileNotice('목록을 일부만 불러와 선택한 모듈을 확인할 수 없습니다. 목록을 새로고침하고 다시 선택해 주세요.')
        return
      }
      clearRemovedInstallation()
      setPendingInstallation(null)
      setTargetInstallId(CREATE_NEW_INSTALLATION)
      setIdentityKind('installation')
      setIdentityKeeper(keepers[0] ?? '')
      setInstallReconcileNotice('선택했던 설치 모듈이 목록에서 사라져 새 모듈 자동 생성으로 전환했습니다.')
    }
  }, [step, selectedChoice, busyStage, targetInstallId, pendingInstallation, props.loading, props.inventoryRead, dynamicDecls, direction, keepers, setTargetInstallId])

  const computeDefaultsForChoiceAndDirection = (
    choice: WizardTriggerChoice,
    dir: 'inbound' | 'outbound',
    installId: string,
  ) => {
    const proto = choice.defaultProtocol
    const decl = dynamicDecls.find((d) => d.installationId === installId) ?? null
    const existingIds = new Set((decl?.bindings ?? []).map((b) => b.id))
    // A Webhook can use a fresh port. Device bindings need the canonical
    // port even if their binding ID is given a unique suffix.

    const defaults = webhookDefaults(proto, dir)
    const baseId = dir === choice.defaultDirection ? choice.defaultBindingId : defaults.id
    const basePort = dir === choice.defaultDirection ? choice.defaultPort : defaults.port
    const nextBindingId = uniqueId(baseId, existingIds)
    const nextPortName = choice.source === 'signal' ? basePort : freeWebhookPort(basePort, dir, decl?.bindings ?? [])
    const nextTolerance = webhookTolerance(proto, dir)
    const siblingIdentity = decl?.bindings[0]?.identity ?? null
    const nextIdentityKind: 'installation' | 'keeper' = siblingIdentity?.kind === 'keeper' ? 'keeper' : 'installation'
    const nextIdentityKeeper = siblingIdentity?.kind === 'keeper' ? siblingIdentity.keeper : (keepers[0] ?? '')

    return {
      proto,
      bindingId: nextBindingId,
      portName: nextPortName,
      toleranceText: nextTolerance,
      identityKind: nextIdentityKind,
      identityKeeper: nextIdentityKeeper,
    }
  }

  const applyDefaultsForChoiceAndDirection = (
    choice: WizardTriggerChoice,
    dir: 'inbound' | 'outbound',
    installId: string,
    change: 'trigger' | 'installation' | 'direction',
  ) => {
    const defaults = computeDefaultsForChoiceAndDirection(choice, dir, installId)
    if (change === 'installation' && installId !== targetInstallId) newInstallationSecrets(choice, defaults.proto)
    if (change === 'direction' && dir !== direction) {
      // A key pasted for one sender must not follow a different destination.
      generateSecret(defaults.proto)
      setCustomSender(false)
    }
    setDirection(dir)
    setProtocol(defaults.proto)
    setBindingId(defaults.bindingId)
    setPortName(defaults.portName)
    if (change === 'trigger' || dir === 'inbound') setDestination('')
    setShowSecret(false)
    setToleranceText(defaults.toleranceText)
    // Ownership belongs to the installation, independently of the direction.
    if (change === 'direction') return
    setIdentityKind(defaults.identityKind)
    setIdentityKeeper(defaults.identityKeeper)
  }

  const handleChooseTrigger = (choice: WizardTriggerChoice) => {
    if (submitInFlightRef.current || busyStage !== null) return
    const requestedId = props.preferredInstallationId || null
    // A cached inventory can omit a newly requested module or show its device port as free.
    const pending = props.loading && (declarations.length === 0 || choice.source === 'signal'
      || (requestedId !== null && !dynamicDecls.some(d => d.installationId === requestedId)))
    const suggested = pending ? undefined : suggestedInstallation(dynamicDecls, choice, requestedId)
    const installId = suggested?.installationId ?? CREATE_NEW_INSTALLATION
    setSelectedChoice(choice)
    setCustomSender(false)
    setTargetInstallId(installId)
    setPendingInstallation(pending ? { requestedId } : null)
    setInstallReconcileNotice(!pending && requestedId && !suggested
      ? unavailableInstallationNotice(dynamicDecls, requestedId)
      : null)
    applyDefaultsForChoiceAndDirection(choice, choice.defaultDirection, installId, 'trigger')
    setSignalArg(choice.argDefault ?? '')
    generateSecret(choice.defaultProtocol)
    setEphemeralBridgeToken(
      choice.signalKind === 'websocket' || choice.signalKind === 'call_poke'
        ? generateBridgeToken()
        : '',
    )
    setShowSecret(false)
    setFillSecretInCmd(false)
    setReplaceSecretOpen(false)
    setReplaceSecretInput('')
    setReplaceSecretVisible(false)
    setReplaceSecretError(null)
    setPatchActionError(null)
    setTargetQuery('')
    setAdvancedOpen(false)
    setFormError(null)
    setPokeReceipt(null)
    setPokeError(null)
    pokeEvidenceAbortRef.current?.abort()
    pokeEvidenceGenRef.current += 1
    setPokeEvidenceBusy(false)
    setPokeEvidence(null)
    setPokeEvidenceError(null)
    setCompletion(null)
    setStep(2)
  }

  // Resolve only catalog identifiers. Going back to the picker or updating the
  // inventory must not re-select the trigger or replace edits in an open form.
  const openInitialChoice = useEffectEvent((id: string) => {
    const choice = WIZARD_TRIGGER_CHOICES.find(c => c.id === id)
    if (step === 1 && choice) handleChooseTrigger(choice)
  })
  useEffect(() => {
    if (props.initialChoiceId) openInitialChoice(props.initialChoiceId)
  }, [props.initialChoiceId])

  const handleResetToStep1 = () => {
    if (bindingWriteInFlight()) return
    // Cancel any in-flight Step 2/3 async effects so stale resolutions cannot touch the next trigger.
    pokeEvidenceAbortRef.current?.abort()
    tunnelAbortRef.current?.abort()
    remoteAbortRef.current?.abort()
    submitGenRef.current += 1
    pokeGenRef.current += 1
    pokeEvidenceGenRef.current += 1
    credentialWriteGenRef.current += 1
    patchActionGenRef.current += 1
    tunnelFetchGenRef.current += 1
    tunnelMutGenRef.current += 1
    remoteLoadGenRef.current += 1
    remoteSubmitGenRef.current += 1
    submitInFlightRef.current = false
    pokeInFlightRef.current = false
    credentialWriteInFlightRef.current = false
    patchActionInFlightRef.current = false
    tunnelMutInFlightRef.current = false
    remoteSubmitInFlightRef.current = false
    setBusyStage(null)
    setQuickConnectChoiceId(null)
    setPokeBusy(false)
    setPokeEvidenceBusy(false)
    setRetryKeyBusy(false)
    setReplaceSecretBusy(false)
    setReplaceSecretOpen(false)
    setTunnelStatus(null)
    setTunnelLegacyUnsupported(false)
    setTunnelBusy(false)
    setTunnelLoading(false)
    setTunnelError(null)
    setRemoteTargets(null)
    setRemoteLoading(false)
    setRemoteLoadError(null)
    setRemoteCredKey('')
    setRemoteRepoSlug('')
    setRemoteAllPublicTeams(true)
    setRemoteTeamId('')
    setRemoteEvents([])
    setRemoteBusy(false)
    setRemoteError(null)
    setRemoteReceipt(null)
    setPatchActionBusy(false)
    setPatchActionError(null)
    clearTransientFields()
    setSelectedChoice(null)
    setPendingInstallation(null)
    setTargetQuery('')
    setInstallReconcileNotice(null)
    setFormError(null)
    setCompletion(null)
    setPokeReceipt(null)
    setPokeError(null)
    setPokeEvidence(null)
    setPokeEvidenceError(null)
    setStep(1)
  }

  const selectedDecl = dynamicDecls.find((d) => d.installationId === targetInstallId) ?? null
  const replaced = selectedDecl !== null && webhookSelectionKey(selectedDecl) !== selection.key
  const resetReplacedSelection = useEffectEvent(() => {
    handleResetToStep1()
    setInstallReconcileNotice('선택한 모듈이 바뀌어 입력한 키와 주소를 지웠습니다. 연결을 다시 선택해 주세요.')
  })
  useEffect(() => {
    if (step === 2 && busyStage === null && replaced) resetReplacedSelection()
  }, [step, busyStage, replaced])
  const siblingIdentityLocked = selectedDecl !== null && selectedDecl.bindings.length > 0
    ? selectedDecl.bindings[0]!.identity
    : null
  const lockedKeeperCannotProvision = siblingIdentityLocked?.kind === 'keeper'
    && selectedDecl !== null
    && selectedDecl.bindings.some((b) => !b.canProvision)

  const plannedInstallId = selectedDecl !== null
    ? selectedDecl.installationId
    : uniqueId(
        selectedChoice?.source === 'signal' ? 'signal-hub' : 'webhook-hub',
        new Set(declarations.map((d) => d.installationId)),
      )
  const plannedRunId = selectedDecl?.runId ?? 'default'

  const plannedJacks = selectedChoice !== null
    ? computePlannedJacks({
        direction,
        runId: plannedRunId,
        installationId: plannedInstallId,
        port: portName.trim() || selectedChoice.defaultPort,
        target,
        groupInPort,
        outboundEvent,
      })
    : null

  const selectedGroup = target.kind === 'group' ? groups.find(g => g.id === target.id) : undefined
  const missingTarget = (target.kind === 'keeper' && !keepers.includes(target.name))
    || (target.kind === 'group' && !selectedGroup)
  const pendingPatch = target.kind !== 'none' && (wirePatch?.kind === 'loading' || wirePatch?.kind === 'unavailable')
  const sharedInput = direction === 'inbound'
    && selectedDecl?.bindings.some(b => b.direction === 'inbound' && b.port === portName.trim())
  const waitingForInventory = pendingInstallation !== null || Boolean(props.loading
    && (declarations.length === 0 || (step === 2 && targetInstallId !== CREATE_NEW_INSTALLATION && selectedDecl === null)))
  const runConnect = async (params: {
    readonly choice: WizardTriggerChoice
    readonly direction: 'inbound' | 'outbound'
    readonly protocol: WebhookProtocol
    readonly targetInstallId: string
    readonly bindingId: string
    readonly portName: string
    readonly destination: string
    readonly toleranceText: string
    readonly identityKind: 'installation' | 'keeper'
    readonly identityKeeper: string
    readonly secret: string
    readonly signalArg: string
    readonly target: TargetSelection
    readonly fromStep1: boolean
  }) => {
    if (pendingPatch || missingTarget || submitInFlightRef.current || busyStage !== null || waitingForInventory) return

    let movedToStep2 = false
    const failWith = (message: string) => {
      setFormError(message)
      if (params.fromStep1) {
        movedToStep2 = true
        setStep(2)
      }
    }

    if (params.choice.signalKind !== undefined) {
      const error = signalArgumentError(params.choice.signalKind, params.signalArg)
      if (error !== null) {
        failWith(error)
        return
      }
    }

    const trimmedKey = params.secret.trim()
    if (/[\x00-\x1f\x7f]/.test(trimmedKey)) {
      failWith('서명 키에 줄바꿈이나 제어문자가 포함되어 있습니다. 공백·줄바꿈을 제거한 키를 입력해 주세요.')
      return
    }
    const keyErr = validateWebhookKey(params.protocol, trimmedKey)
    if (keyErr !== null) {
      failWith(keyErr)
      return
    }
    // Keep stored ephemeralSecret byte-identical to what we provision on the server.
    setEphemeralSecret(trimmedKey)

    const targetDecl = dynamicDecls.find((d) => d.installationId === params.targetInstallId) ?? null
    const targetSiblingIdentity = targetDecl !== null && targetDecl.bindings.length > 0
      ? targetDecl.bindings[0]!.identity
      : null
    const effectiveIdentity: WebhookIdentity = targetSiblingIdentity
      ?? (params.identityKind === 'keeper'
        ? { kind: 'keeper', keeper: params.identityKeeper.trim() }
        : { kind: 'installation' })

    const secretName = `${params.bindingId.trim().replace(/[^a-zA-Z0-9._-]/g, '_') || 'trigger'}_key`
    const draftCheck = validateWebhookDraft(
      {
        id: params.bindingId,
        direction: params.direction,
        port: params.portName,
        destination: params.destination,
        identityKind: effectiveIdentity.kind,
        keeperName: effectiveIdentity.kind === 'keeper' ? effectiveIdentity.keeper : '',
        protocol: params.protocol,
        secretName: isSafeWebhookComponent(secretName) ? secretName : 'trigger_key',
        timestampToleranceSeconds: params.toleranceText,
      },
      targetDecl?.bindings ?? [],
      null,
    )
    if (!draftCheck.ok) {
      failWith(draftCheck.error)
      return
    }

    if (params.choice.signalKind !== undefined) {
      const { webhookId, spec } = draftCheck.value
      const transport = spec.direction === 'inbound'
        ? signalTransportForBinding({ id: webhookId, port: spec.outputId, direction: spec.direction })
        : null
      if (transport?.id !== params.choice.signalKind) {
        setAdvancedOpen(true)
        const reason = transport === null
          ? '이 연결 ID와 포트만으로는 신호 종류를 확인할 수 없습니다.'
          : `이 포트와 연결 ID는 ${transport.shortLabel} 신호로 열립니다.`
        failWith(`${reason} ${params.choice.shortLabel} 연결을 유지하려면 Patchbay 포트 이름을 ${params.choice.defaultPort}로 바꾸세요.`)
        return
      }
    }

    const nextPlannedInstallId = targetDecl !== null
      ? targetDecl.installationId
      : uniqueId(
          params.choice.source === 'signal' ? 'signal-hub' : 'webhook-hub',
          new Set(declarations.map((d) => d.installationId)),
        )

    submitInFlightRef.current = true
    const gen = ++submitGenRef.current
    const startEpoch = currentSessionEpoch()
    const stillActive = () =>
      mountedRef.current && submitGenRef.current === gen && isEpochCurrent(startEpoch)

    setFormError(null)
    setPatchActionError(null)
    setReplaceSecretError(null)
    if (params.fromStep1) setQuickConnectChoiceId(params.choice.id)
    setBusyStage('1/4 트리거 모듈 준비 중...')
    let declarationMutated = false
    let refreshed = false
    let completedStep3 = false

    try {
      let savedDoc: DeclarationDocument
      let installId: string
      let runId: string

      if (targetDecl === null) {
        // Discover package manifest_path cleanly: prefer exact package match from
        // existing declarations, then server catalog for preferredPkg, then fallback.
        const preferredPkg = params.choice.source === 'signal' ? 'signal-triggers' : 'webhook'
        const exactExisting =
          declarations.find((d) => d.packageId === preferredPkg && d.manifestPath !== null)?.manifestPath ?? null
        const fallbackExisting =
          declarations.find((d) => isDynamicWebhookPackage(d.packageId) && d.manifestPath !== null)?.manifestPath ?? null
        let manifestPath: string | null = exactExisting

        if (manifestPath === null) {
          const catRes = await apiGet<{ readonly webhook: string | null; readonly signalTriggers: string | null }>(
            CATALOG_PATH,
            { decode: extractCatalogManifests },
          )
          if (!stillActive()) return
          if (catRes.ok) {
            manifestPath = params.choice.source === 'signal'
              ? (catRes.value.signalTriggers ?? fallbackExisting ?? catRes.value.webhook)
              : (catRes.value.webhook ?? fallbackExisting ?? catRes.value.signalTriggers)
          } else {
            if (catRes.error.kind === 'aborted' || catRes.error.kind === 'epoch_stale') return
            if (fallbackExisting !== null) {
              manifestPath = fallbackExisting
            } else {
              failWith(`패키지 카탈로그 조회 실패: ${catRes.error.message}`)
              return
            }
          }
        }
        if (manifestPath === null) {
          failWith('webhook 또는 signal-triggers 패키지를 찾지 못했습니다. 상단 상세 탭의 "+ 새 Webhook / 트리거 설치"에서 manifest_path를 직접 지정해 주세요.')
          return
        }

        installId = nextPlannedInstallId
        runId = 'default'
        // Stateless text transform first, then single atomic `mode: 'create'` write so no empty orphan file can be left on failure.
        setBusyStage('2/4 트리거 잭 선언 생성 중...')
        const baseToml = buildFreshDeclarationToml({ id: installId, runId, manifestPath })
        const edited = await requestEditedText(baseToml, {
          kind: 'add_webhook',
          webhookId: draftCheck.value.webhookId,
          webhook: draftCheck.value.spec,
        })
        if (!stillActive()) return
        if (!edited.ok) {
          if (!edited.error.stale) failWith(`연결 구성 실패: ${edited.error.message}`)
          return
        }
        const createRes = await apiMutate<DeclarationReceipt>('POST', DECLARATION_PATH, {
          mode: 'create',
          file_name: `${installId}.toml`,
          source_text: edited.value,
        }, { decode: decodeDeclarationReceipt })
        if (createRes.ok) declarationMutated = true
        if (!stillActive()) return
        if (!createRes.ok) {
          if (createRes.error.kind === 'aborted' || createRes.error.kind === 'epoch_stale') return
          failWith(`트리거 모듈 생성 실패: ${createRes.error.message}`)
          if (createRes.error.kind === 'conflict_cas' || createRes.error.status === 409) {
            onRefreshAllRef.current()
          }
          return
        }
        savedDoc = createRes.value.document
      } else {
        installId = targetDecl.installationId
        runId = targetDecl.runId
        const readRes = await apiGet<DeclarationDocument>(
          `${DECLARATION_PATH}?source_path=${encodeURIComponent(targetDecl.sourcePath)}`,
          { decode: (raw) => decodeDeclarationDocument(raw, `GET ${DECLARATION_PATH}`) },
        )
        if (!stillActive()) return
        if (!readRes.ok) {
          if (readRes.error.kind === 'aborted' || readRes.error.kind === 'epoch_stale') return
          failWith(`선언 파일 읽기 실패: ${readRes.error.message}`)
          return
        }
        const currentDoc = readRes.value
        if (!matchesWebhookSource(currentDoc, targetDecl)) {
          failWith('선언 파일이 그사이 바뀌었습니다. 최신 상태를 확인한 뒤 다시 시도해 주세요.')
          onRefreshAllRef.current()
          return
        }
        const needsEnable = !targetDecl.enabled || currentDoc.enabled === false
        const needsAuthority = !targetDecl.operatorAuthority

        setBusyStage('2/4 트리거 잭 선언 저장 중...')
        let workingText = currentDoc.sourceText
        if (needsEnable) {
          const res = await requestEditedText(workingText, { kind: 'set_enabled', enabled: true })
          if (!stillActive()) return
          if (!res.ok) {
            if (!res.error.stale) failWith(`선언 활성화 실패: ${res.error.message}`)
            return
          }
          workingText = res.value
        }
        if (needsAuthority) {
          const res = await requestEditedText(workingText, { kind: 'set_operator_authority', operatorAuthority: true })
          if (!stillActive()) return
          if (!res.ok) {
            if (!res.error.stale) failWith(`operator_authority 활성화 실패: ${res.error.message}`)
            return
          }
          workingText = res.value
        }
        const added = await requestEditedText(workingText, {
          kind: 'add_webhook',
          webhookId: draftCheck.value.webhookId,
          webhook: draftCheck.value.spec,
        })
        if (!stillActive()) return
        if (!added.ok) {
          if (!added.error.stale) failWith(`연결 추가 실패: ${added.error.message}`)
          return
        }
        const savedRes = await apiMutate<DeclarationReceipt>('POST', DECLARATION_PATH, {
          mode: 'save',
          file_name: currentDoc.fileName,
          source_text: added.value,
          expected_source_revision: currentDoc.sourceRevision,
        }, { decode: decodeDeclarationReceipt })
        if (savedRes.ok) declarationMutated = true
        if (!stillActive()) return
        if (!savedRes.ok) {
          if (savedRes.error.kind === 'aborted' || savedRes.error.kind === 'epoch_stale') return
          failWith(`선언 저장 실패: ${savedRes.error.message}`)
          if (savedRes.error.kind === 'conflict_cas' || savedRes.error.status === 409) {
            onRefreshAllRef.current()
          }
          return
        }
        savedDoc = savedRes.value.document
      }

      const savedSource = { installationId: installId, fileName: savedDoc.fileName, sourcePath: savedDoc.sourcePath, sourceRevision: savedDoc.sourceRevision }
      const previousKey = targetDecl ? webhookSelectionKey(targetDecl) : null
      const invalidated = () => replacedBinding(wireRef.current, savedSource, previousKey)
      const stop = (notice?: string) => {
        refreshed = true
        invalidateBinding(notice)
      }
      if ((savedDoc.installationId !== undefined && savedDoc.installationId !== installId)
        || (targetDecl && savedDoc.sourcePath !== targetDecl.sourcePath) || invalidated()) return stop()

      // Step 3: Provision signing key immediately against the fresh saved sourceRevision.
      setBusyStage('3/4 서명 키 등록 중...')
      const provReq = {
        installationId: installId,
        bindingId: draftCheck.value.webhookId,
        expectedSourceRevision: savedDoc.sourceRevision,
        key: trimmedKey,
      }
      const provRes = effectiveIdentity.kind === 'keeper'
        ? await provisionKeeperWebhookKey(effectiveIdentity.keeper, provReq)
        : await provisionInstallationWebhookKey(provReq)
      if (!stillActive()) return
      if (invalidated()) return stop()
      let keyProvisioned = false
      let keyCanRetry = false
      let keyError: string | null = null
      if (provRes.ok) {
        keyProvisioned = true
      } else {
        const failure = credentialFailure(provRes.error)
        if (failure === 'ignore') return
        if (failure === 'reselect') return stop()
        if (failure === 'edit') return stop(`모듈 설정은 저장했습니다. ${credentialInputNotice(provRes.error)} 저장한 모듈에서 키를 다시 등록하세요.`)
        keyError = provRes.error.message
        keyCanRetry = true
      }

      // Step 4: Auto-wire real Patchbay cable using the latest callback ref.
      const finalPort = draftCheck.value.spec.direction === 'inbound'
        ? draftCheck.value.spec.outputId
        : draftCheck.value.spec.actionId
      const resolvedRunId = savedDoc.runId ?? runId
      const resolvedJacks = computePlannedJacks({
        direction: params.direction,
        runId: resolvedRunId,
        installationId: installId,
        port: finalPort,
        target: params.target,
        groupInPort,
        outboundEvent,
      })

      let wireOutcome: WizardWireOutcome = { state: 'skipped', reason: '직접 연결 선택' }
      const current = wireRef.current
      const wireFn = current.onWireCable
      const recipient = params.target
      const targetLost = (recipient.kind === 'keeper' && !current.keepers.includes(recipient.name))
        || (recipient.kind === 'group' && !current.groups.some(g => g.id === recipient.id))
      if (resolvedJacks && (targetLost || !sameWiringTarget(wirePatch, current.wirePatch))) {
        wireOutcome = { state: 'skipped', reason: '저장 중 패치 또는 대상이 바뀌어 자동 연결을 건너뛰었습니다.' }
      } else if (resolvedJacks !== null && wireFn !== undefined) {
        setBusyStage('4/4 Patchbay 케이블 자동 연결 중...')
        wireOutcome = await wireFn(resolvedJacks.fromJack, resolvedJacks.toJack)
        if (!stillActive()) return
        if (invalidated()) return stop()
      }

      const patchbayJack = params.direction === 'inbound'
        ? `addon:${resolvedRunId}/${installId}.out.${finalPort}`
        : `addon:${resolvedRunId}/${installId}.in.act:${finalPort}`
      const endpointPath = params.direction === 'inbound'
        ? `/api/v1/lane-webhooks/${encodeURIComponent(installId)}/${encodeURIComponent(draftCheck.value.webhookId)}`
        : null

      if (params.choice.signalKind !== undefined) {
        wireRef.current.onSignalConfigured?.(savedSource, draftCheck.value.webhookId, finalPort, params.signalArg)
      }
      onSelectInstallationRef.current(installId)
      refreshed = true
      const refreshId = onRefreshAllRef.current()

      setReplaceSecretInput('')
      setReplaceSecretVisible(false)
      setReplaceSecretError(null)
      const providerKeyPending = params.direction === 'inbound' && params.choice.source === 'webhook'
        && needsWebhookKey(WEBHOOK_PROTOCOL_INFO[params.protocol].keyMode, !params.fromStep1 && customSender)
        && (params.fromStep1 || !secretProvided)
      setReplaceSecretOpen(providerKeyPending)

      setCompletion({
        createdEpoch: startEpoch,
        choice: params.choice,
        direction: params.direction,
        protocol: params.protocol,
        installationId: installId,
        runId: resolvedRunId,
        bindingId: draftCheck.value.webhookId,
        port: finalPort,
        patchbayJack,
        endpointPath,
        destination: draftCheck.value.spec.direction === 'outbound' ? draftCheck.value.spec.destination : null,
        toleranceSeconds: draftCheck.value.spec.direction === 'inbound'
          ? (draftCheck.value.spec.timestampToleranceSeconds ?? null)
          : null,
        signalArg: params.signalArg,
        identity: effectiveIdentity,
        fileName: savedDoc.fileName,
        sourcePath: savedDoc.sourcePath,
        sourceRevision: savedDoc.sourceRevision,
        previousKey,
        refreshId: typeof refreshId === 'number' ? refreshId : undefined,
        keyProvisioned,
        providerKeyPending,
        keyCanRetry,
        keyError,
        wireOutcome,
      })
      if (keyProvisioned && (providerKeyPending || isUrlTokenOutbound(params.direction, params.protocol))) {
        // Provider setup and automatic registration only use the host copy.
        // Keep a failed write available for the explicit retry action.
        clearTransientFields()
      }

      completedStep3 = true
      setStep(3)
      pushShellToast(
        keyProvisioned && providerKeyPending
          ? '수신 주소를 만들었습니다. 서비스에서 발급한 키를 저장하세요.'
          : keyProvisioned ? `${params.choice.shortLabel} 설정과 서명 키를 저장했습니다.`
          : '선언은 저장됐지만 서명 키 등록이 필요합니다. 아래 안내를 확인해 주세요.',
        keyProvisioned && !providerKeyPending ? 'success' : 'info',
      )
    } finally {
      if (declarationMutated && !refreshed && isEpochCurrent(startEpoch)) {
        onRefreshAllRef.current()
      }
      if (
        params.fromStep1
        && !completedStep3
        && !movedToStep2
        && mountedRef.current
        && submitGenRef.current === gen
      ) {
        // If quick-connect exited early without entering Step 2 or Step 3 (e.g. aborted/stale), never leave a generated key on Step 1.
        setEphemeralSecret('')
      }
      if (submitGenRef.current === gen) {
        submitInFlightRef.current = false
        if (mountedRef.current) {
          setBusyStage(null)
          setQuickConnectChoiceId(null)
        }
      }
    }
  }

  const handleSubmit = async (event: SyntheticEvent) => {
    event.preventDefault()
    if (selectedChoice === null || replaced || (targetInstallId !== CREATE_NEW_INSTALLATION && selectedDecl === null)) return
    await runConnect({
      choice: selectedChoice,
      direction,
      protocol,
      targetInstallId,
      bindingId,
      portName,
      destination,
      toleranceText,
      identityKind,
      identityKeeper,
      secret: ephemeralSecret,
      signalArg,
      target,
      fromStep1: false,
    })
  }

  const handleQuickConnect = async (choice: WizardTriggerChoice) => {
    if (pendingPatch || missingTarget || submitInFlightRef.current || busyStage !== null || waitingForInventory) return
    const requestedId = props.preferredInstallationId || null
    const suggested = suggestedInstallation(dynamicDecls, choice, requestedId)
    // An unresolved preference or a choice between modules requires the setup form.
    if (props.loading || (!suggested && (requestedId || dynamicDecls.length > 0))
      || (suggested && (!suggested.enabled || !suggested.operatorAuthority))) {
      handleChooseTrigger(choice)
      return
    }
    const installId = suggested?.installationId ?? CREATE_NEW_INSTALLATION
    const dir = choice.defaultDirection
    const defaults = computeDefaultsForChoiceAndDirection(choice, dir, installId)
    const freshSecret = generateWebhookKey(defaults.proto)

    setSelectedChoice(choice)
    setCustomSender(false)
    setTargetInstallId(installId)
    setPendingInstallation(null)
    setInstallReconcileNotice(null)
    setDirection(dir)
    setProtocol(defaults.proto)
    setBindingId(defaults.bindingId)
    setPortName(defaults.portName)
    setDestination('')
    setToleranceText(defaults.toleranceText)
    setIdentityKind(defaults.identityKind)
    setIdentityKeeper(defaults.identityKeeper)
    setSignalArg(choice.argDefault ?? '')
    setSecretProvided(false)
    setEphemeralSecret(freshSecret)
    setEphemeralBridgeToken('')
    setShowSecret(false)
    setFillSecretInCmd(false)
    setAdvancedOpen(false)
    setFormError(null)
    setPokeReceipt(null)
    setPokeError(null)
    pokeEvidenceAbortRef.current?.abort()
    pokeEvidenceGenRef.current += 1
    setPokeEvidenceBusy(false)
    setPokeEvidence(null)
    setPokeEvidenceError(null)
    setCompletion(null)

    await runConnect({
      choice,
      direction: dir,
      protocol: defaults.proto,
      targetInstallId: installId,
      bindingId: defaults.bindingId,
      portName: defaults.portName,
      destination: '',
      toleranceText: defaults.toleranceText,
      identityKind: defaults.identityKind,
      identityKeeper: defaults.identityKeeper,
      secret: freshSecret,
      signalArg: choice.argDefault ?? '',
      target,
      fromStep1: true,
    })
  }

  const handleReplaceSecret = async (event: SyntheticEvent) => {
    event.preventDefault()
    if (
      completion === null
      || !isEpochCurrent(completion.createdEpoch)
      || bindingWriteInFlight()
    ) return
    const trimmed = replaceSecretInput.trim()
    if (trimmed === '') {
      setReplaceSecretError('교체할 외부 서비스 서명 시크릿을 입력해 주세요.')
      return
    }
    if (/[\x00-\x1f\x7f]/.test(trimmed)) {
      setReplaceSecretError('서명 키에 줄바꿈이나 제어문자가 포함되어 있습니다.')
      return
    }
    const validationErr = validateWebhookKey(completion.protocol, trimmed)
    if (validationErr !== null) {
      setReplaceSecretError(validationErr)
      return
    }
    credentialWriteInFlightRef.current = true
    const gen = ++credentialWriteGenRef.current
    const startEpoch = completion.createdEpoch
    const stillActive = () =>
      mountedRef.current && credentialWriteGenRef.current === gen && isEpochCurrent(startEpoch)
    setReplaceSecretBusy(true)
    setReplaceSecretError(null)
    try {
      const req = {
        installationId: completion.installationId,
        bindingId: completion.bindingId,
        expectedSourceRevision: completion.sourceRevision,
        key: trimmed,
      }
      const res = completion.identity.kind === 'keeper'
        ? await provisionKeeperWebhookKey(completion.identity.keeper, req)
        : await provisionInstallationWebhookKey(req)
      if (!stillActive()) return
      if (!res.ok) {
        const failure = credentialFailure(res.error)
        if (failure === 'ignore') return
        if (failure === 'reselect') return invalidateBinding()
        setReplaceSecretError(failure === 'edit' ? credentialInputNotice(res.error) : res.error.message)
        return
      }
      setEphemeralSecret(trimmed)
      setFillSecretInCmd(false)
      setSecretProvided(true)
      setReplaceSecretInput('')
      setReplaceSecretVisible(false)
      setReplaceSecretOpen(false)
      setRemoteReceipt(null)
      setRemoteError(null)
      setCompletion((cur) => cur === null ? null : { ...cur, keyProvisioned: true, providerKeyPending: false, keyCanRetry: false, keyError: null })
      pushShellToast('외부 서비스 시크릿으로 서명 키를 교체했습니다.', 'success')
      onRefreshAllRef.current()
    } finally {
      if (credentialWriteGenRef.current === gen) {
        credentialWriteInFlightRef.current = false
        if (mountedRef.current) setReplaceSecretBusy(false)
      }
    }
  }

  const handleInlinePatchAction = async (mode: 'save_draft' | 'activate') => {
    if (
      completion === null
      || !('fromJack' in completion.wireOutcome)
      || !isEpochCurrent(completion.createdEpoch)
      || patchActionInFlightRef.current
    ) return
    const fn = mode === 'save_draft' ? wireRef.current.onSaveDraftPatch : wireRef.current.onActivatePatch
    if (fn === undefined) return
    const actionTarget: WizardPatchActionTarget = {
      patchId: completion.wireOutcome.patchId,
      fromJack: completion.wireOutcome.fromJack,
      toJack: completion.wireOutcome.toJack,
    }
    patchActionInFlightRef.current = true
    const gen = ++patchActionGenRef.current
    const startEpoch = completion.createdEpoch
    const stillActive = () =>
      mountedRef.current && patchActionGenRef.current === gen && isEpochCurrent(startEpoch)
    setPatchActionBusy(true)
    setPatchActionError(null)
    try {
      const read = await apiGet<DeclarationDocument>(
        `${DECLARATION_PATH}?source_path=${encodeURIComponent(completion.sourcePath)}`,
        { decode: raw => decodeDeclarationDocument(raw, `GET ${DECLARATION_PATH}`) },
      )
      if (!stillActive()) return
      if (!read.ok) {
        setPatchActionError('현재 연결 설정을 확인하지 못했습니다. 다시 시도해 주세요.')
        return
      }
      if (!matchesWebhookSource(read.value, completion)) return invalidateBinding()
      const res = await fn(actionTarget)
      if (!stillActive()) return
      if (!res.ok) {
        setPatchActionError(res.message)
        return
      }
      setCompletion((cur) => {
        if (cur === null || !('fromJack' in cur.wireOutcome)) return cur
        return {
          ...cur,
          wireOutcome: {
            state: 'saved',
            patchId: res.patchId ?? cur.wireOutcome.patchId,
            patchName: res.patchName,
            patchEnabled: res.patchEnabled,
            fromJack: cur.wireOutcome.fromJack,
            toJack: cur.wireOutcome.toJack,
          },
        }
      })
      pushShellToast(
        res.patchEnabled
          ? `패치 "${res.patchName}" 저장 및 활성화 완료!`
          : `패치 "${res.patchName}" 저장 완료!`,
        'success',
      )
    } finally {
      if (patchActionGenRef.current === gen) {
        patchActionInFlightRef.current = false
        if (mountedRef.current) setPatchActionBusy(false)
      }
    }
  }

  const handleRetryProvisionKey = async () => {
    const cleanKey = ephemeralSecret.trim()
    if (
      completion === null
      || !isEpochCurrent(completion.createdEpoch)
      || !completion.keyCanRetry
      || bindingWriteInFlight()
      || cleanKey === ''
    ) return
    credentialWriteInFlightRef.current = true
    const gen = ++credentialWriteGenRef.current
    const startEpoch = completion.createdEpoch
    const stillActive = () =>
      mountedRef.current && credentialWriteGenRef.current === gen && isEpochCurrent(startEpoch)
    setRetryKeyBusy(true)
    try {
      const req = {
        installationId: completion.installationId,
        bindingId: completion.bindingId,
        expectedSourceRevision: completion.sourceRevision,
        key: cleanKey,
      }
      const res = completion.identity.kind === 'keeper'
        ? await provisionKeeperWebhookKey(completion.identity.keeper, req)
        : await provisionInstallationWebhookKey(req)
      if (!stillActive()) return
      if (res.ok) {
        if (completion.providerKeyPending || isUrlTokenOutbound(completion.direction, completion.protocol)) {
          clearTransientFields()
        }
        setCompletion((cur) => cur === null ? null : { ...cur, keyProvisioned: true, keyCanRetry: false, keyError: null })
        if (completion.providerKeyPending) {
          pushShellToast('임시 키를 저장했습니다. 서비스에서 발급한 키를 등록하세요.', 'info')
        } else {
          pushShellToast('서명 키를 저장했습니다. 이제 바로 테스트할 수 있습니다.', 'success')
        }
        onRefreshAllRef.current()
      } else {
        const failure = credentialFailure(res.error)
        if (failure === 'ignore') return
        if (failure === 'reselect') return invalidateBinding()
        if (failure === 'edit') return invalidateBinding(`${credentialInputNotice(res.error)} 저장한 모듈에서 키를 다시 등록하세요.`)
        setCompletion(cur => cur && { ...cur, keyError: res.error.message })
      }
    } finally {
      if (credentialWriteGenRef.current === gen) {
        credentialWriteInFlightRef.current = false
        if (mountedRef.current) setRetryKeyBusy(false)
      }
    }
  }

  const handleTestPokeNow = async () => {
    if (
      completion === null
      || !isEpochCurrent(completion.createdEpoch)
      || !completion.keyProvisioned
      || completion.direction !== 'inbound'
      || pokeInFlightRef.current
    ) return
    pokeInFlightRef.current = true
    const gen = ++pokeGenRef.current
    const startEpoch = completion.createdEpoch
    pokeEvidenceAbortRef.current?.abort()
    pokeEvidenceGenRef.current += 1
    setPokeEvidenceBusy(false)
    setPokeEvidence(null)
    setPokeEvidenceError(null)
    setPokeReceipt(null)
    setPokeBusy(true)
    setPokeError(null)
    try {
      const res = await pokeInboundWebhook({
        expectedSourceRevision: completion.sourceRevision,
        installationId: completion.installationId,
        bindingId: completion.bindingId,
        payload: {
          source: 'patchbay_trigger_wizard',
          trigger: completion.choice.id,
          ...(completion.choice.signalKind ? { trigger_kind: completion.choice.signalKind } : {}),
        },
      })
      if (!mountedRef.current || pokeGenRef.current !== gen || !isEpochCurrent(startEpoch)) return
      if (!res.ok) {
        if (res.error.kind === 'aborted' || res.error.kind === 'epoch_stale') return
        if (res.error.code === 'declaration_changed') return invalidateBinding()
        setPokeError(res.error.message)
        return
      }
      setPokeReceipt(res.value)
      pushShellToast(`${completion.bindingId} · ${pokeReceiptLabel(res.value)} · ${res.value.eventId}`, 'success')
      onRefreshAllRef.current()
    } finally {
      if (pokeGenRef.current === gen) {
        pokeInFlightRef.current = false
        if (mountedRef.current) setPokeBusy(false)
      }
    }
  }

  const handleTogglePokeEvidence = async () => {
    if (pokeReceipt === null) return
    if (pokeEvidence !== null || pokeEvidenceBusy) {
      pokeEvidenceAbortRef.current?.abort()
      pokeEvidenceGenRef.current += 1
      setPokeEvidenceBusy(false)
      setPokeEvidence(null)
      setPokeEvidenceError(null)
      return
    }
    pokeEvidenceAbortRef.current?.abort()
    const ctrl = new AbortController()
    pokeEvidenceAbortRef.current = ctrl
    const gen = ++pokeEvidenceGenRef.current
    const startEpoch = currentSessionEpoch()
    setPokeEvidenceBusy(true)
    setPokeEvidenceError(null)
    try {
      const ev = await fetchWebhookReceipt(pokeReceipt.eventId, ctrl.signal)
      if (!mountedRef.current || ctrl.signal.aborted || pokeEvidenceGenRef.current !== gen || !isEpochCurrent(startEpoch)) {
        return
      }
      setPokeEvidence(ev)
    } catch (err) {
      if (!mountedRef.current || ctrl.signal.aborted || pokeEvidenceGenRef.current !== gen || !isEpochCurrent(startEpoch)) {
        return
      }
      setPokeEvidenceError(err instanceof Error ? err.message : '수신 원문을 불러오지 못했습니다.')
    } finally {
      if (pokeEvidenceGenRef.current === gen && mountedRef.current) {
        setPokeEvidenceBusy(false)
      }
    }
  }

  const filteredChoices = useMemo(
    () => filterWizardTriggers(searchQuery, category),
    [searchQuery, category],
  )

  const categoryCount = (cat: WizardCategory): number => {
    if (cat === 'all') return WIZARD_TRIGGER_CHOICES.length
    if (cat === 'popular') return WIZARD_TRIGGER_CHOICES.filter((c) => c.popular).length
    return WIZARD_TRIGGER_CHOICES.filter((c) => c.category === cat).length
  }

  const renderWizardWireStage = (params: {
    readonly dir: 'inbound' | 'outbound'
    readonly leftTitle: string
    readonly leftSub: string
    readonly rightTitle: string
    readonly rightSub: string
    readonly fromJack: string
    readonly toJack: string
    readonly patchLabel: string | null
    readonly testId?: string
  }) => {
    const wireColor = params.dir === 'outbound' ? 'var(--pb-orange)' : 'var(--pb-green)'
    const curveD = 'M 8 18 C 54 18, 66 18, 132 18'
    return html`
      <div
        className="pb-wiz-route-preview"
        data-direction=${params.dir}
        data-testid=${params.testId}
      >
        <div className="pb-wiz-wire-stage">
          <div className="pb-wiz-wire-node">
            <strong>${params.leftTitle}</strong>
            <code className="mono">${params.leftSub}</code>
          </div>
          <svg
            className="pb-wiz-wire-svg"
            viewBox="0 0 140 36"
            aria-hidden="true"
            style=${{ ['--wiz-wire-color' as string]: wireColor }}
          >
            <path className="pb-wiz-wire-shadow" d=${curveD} />
            <path className="pb-wiz-wire-glow" d=${curveD} />
            <path className="pb-wiz-wire-core" d=${curveD} />
            <path className="pb-wiz-wire-sheen" d=${curveD} />
            <path className="pb-wiz-wire-flow" d=${curveD} pathLength="100" />
            <circle className="pb-wiz-wire-plug-ring" cx="8" cy="18" r="5.5" />
            <circle className="pb-wiz-wire-plug" cx="8" cy="18" r="3.2" />
            <circle className="pb-wiz-wire-plug-ring" cx="132" cy="18" r="5.5" />
            <circle className="pb-wiz-wire-plug" cx="132" cy="18" r="3.2" />
            <polygon className="pb-wiz-wire-chevron" points="65,13 77,18 65,23 68,18" />
          </svg>
          <div className="pb-wiz-wire-node">
            <strong>${params.rightTitle}</strong>
            <code className="mono">${params.rightSub}</code>
          </div>
        </div>
        <div className="pb-wiz-wire-meta">
          ${params.patchLabel !== null && html`<span>${params.patchLabel}</span>`}
          <details><summary>배선 주소</summary>
            <code>${params.fromJack} → ${params.toJack}</code>
          </details>
        </div>
      </div>
    `
  }

  const targetNotice = missingTarget && html`
    <div className="ap-error" role="alert" data-testid="pb-wiz-target-unavailable">
      선택한 대상(${target.kind === 'keeper' ? `@${target.name}` : target.kind === 'group' ? target.id : ''})이
      현재 목록에 없습니다. 대상이 나타날 때까지 기다리거나 다른 연결 대상을 선택하세요.
    </div>
  `

  const renderStepper = () => html`
    <ol className="pb-wiz-steps" aria-label="빠른 연결 단계">
      <li data-state=${step === 1 ? 'current' : 'done'} aria-current=${step === 1 ? 'step' : undefined}>
        <span className="pb-wiz-step-num">1</span>
        <span>신호 선택</span>
      </li>
      <li data-state=${step === 2 ? 'current' : step > 2 ? 'done' : 'todo'} aria-current=${step === 2 ? 'step' : undefined}>
        <span className="pb-wiz-step-num">2</span>
        <span>대상 설정</span>
      </li>
      <li data-state=${step === 3 ? 'current' : 'todo'} aria-current=${step === 3 ? 'step' : undefined}>
        <span className="pb-wiz-step-num">3</span>
        <span>결과 확인</span>
      </li>
    </ol>
  `

  // ── Step 1: Visual Trigger Picker ───────────────────────────────────────────
  if (step === 1 || selectedChoice === null) {
    return html`
      <div className="pb-wiz" data-testid="pb-trigger-wizard">
        ${renderStepper()}
        ${installReconcileNotice && html`<div className="pb-wiz-status-banner" data-tone="info" role="status">${installReconcileNotice}</div>`}
        <div className="pb-wiz-intro">
          <div className="pb-wiz-search-wrap">
            <${Search} size=${15} aria-hidden="true" />
            <input
              type="search"
              className="pb-wiz-search"
              data-testid="pb-wiz-search"
              aria-label="트리거 검색"
              value=${searchQuery}
              placeholder="트리거 검색: GitHub, Slack, Discord, UDP, 포트노크, 주파수, 블루투스, MQTT, MIDI, 크론..."
              disabled=${busyStage !== null}
              onInput=${(e: SyntheticEvent) => setSearchQuery((e.currentTarget as HTMLInputElement).value)}
              onKeyDown=${(e: ReactKeyboardEvent<HTMLInputElement>) => {
                if (e.key === 'Escape' && !isImeComposing(e) && searchQuery !== '') {
                  e.preventDefault()
                  e.stopPropagation()
                  setSearchQuery('')
                }
              }}
            />
          </div>
          <div className="pb-wiz-cats" role="tablist" aria-label="트리거 분류">
            ${WIZARD_CATEGORIES.map((cat) => {
              const active = category === cat.id
              return html`
                <button
                  key=${cat.id}
                  type="button"
                  role="tab"
                  aria-selected=${active}
                  className="pb-wh-tab"
                  data-active=${active ? 'true' : 'false'}
                  data-testid=${`pb-wiz-cat-${cat.id}`}
                  disabled=${busyStage !== null}
                  onClick=${() => setCategory(cat.id)}
                >
                  ${cat.label} <small>${categoryCount(cat.id)}</small>
                </button>
              `
            })}
          </div>
        </div>

        ${targetNotice}
        ${(missingTarget || keepers.length > 0 || groups.length > 0) && (() => {
          const visibleKeepers = (() => {
            const top = keepers.slice(0, 8)
            if (target.kind === 'keeper' && keepers.includes(target.name) && !top.includes(target.name)) {
              return [target.name, ...top.slice(0, 7)]
            }
            return top
          })()
          const visibleGroups = (() => {
            const top = groups.slice(0, 4)
            if (target.kind === 'group' && !top.some((g) => g.id === target.id)) {
              const found = groups.find((g) => g.id === target.id)
              if (found !== undefined) return [found, ...top.slice(0, 3)]
            }
            return top
          })()
          return html`
          <div className="pb-wiz-quick-target" data-testid="pb-wiz-quick-target">
            <span className="pb-wiz-label">바로 연결할 대상</span>
            <div className="pb-wiz-chips" role="radiogroup" aria-label="바로 연결 대상 선택">
              ${visibleKeepers.map((k) => {
                const active = target.kind === 'keeper' && target.name === k
                return html`
                  <button
                    key=${`quick-keeper:${k}`}
                    type="button"
                    role="radio"
                    aria-checked=${active}
                    className="pb-wh-tab"
                    data-active=${active ? 'true' : 'false'}
                    data-testid=${`pb-wiz-quick-target-keeper-${k}`}
                    disabled=${busyStage !== null}
                    onClick=${() => {
                      setUserPickedTarget(true)
                      setTarget({ kind: 'keeper', name: k })
                    }}
                  >
                    Keeper @${k}
                  </button>
                `
              })}
              ${visibleGroups.map((g) => {
                const active = target.kind === 'group' && target.id === g.id
                return html`
                  <button
                    key=${`quick-group:${g.id}`}
                    type="button"
                    role="radio"
                    aria-checked=${active}
                    className="pb-wh-tab"
                    data-active=${active ? 'true' : 'false'}
                    data-testid=${`pb-wiz-quick-target-group-${g.id}`}
                    disabled=${busyStage !== null}
                    onClick=${() => {
                      setUserPickedTarget(true)
                      setTarget({ kind: 'group', id: g.id })
                    }}
                  >
                    그룹 · ${groupLabel(g)}
                  </button>
                `
              })}
              <button
                type="button"
                role="radio"
                aria-checked=${target.kind === 'none'}
                className="pb-wh-tab"
                data-active=${target.kind === 'none' ? 'true' : 'false'}
                data-testid="pb-wiz-quick-target-none"
                disabled=${busyStage !== null}
                onClick=${() => {
                  setUserPickedTarget(true)
                  setTarget({ kind: 'none' })
                }}
              >
                나중에 연결
              </button>
            </div>
          </div>
          `
        })()}

        ${filteredChoices.length === 0
          ? html`
              <div className="pb-wh-empty">
                "${searchQuery}" 에 맞는 트리거가 없습니다. 검색어를 지우거나 <strong>전체</strong> 탭을 눌러 보세요.
              </div>
            `
          : html`
              <div className="pb-wiz-grid">
                ${filteredChoices.map((choice) => {
                  const dirLabel = choice.bidirectional
                    ? '수신 · 발신'
                    : choice.defaultDirection === 'outbound'
                      ? '발신'
                      : '수신'
                  const dirTone = choice.defaultDirection === 'outbound' && !choice.bidirectional ? 'warn' : 'ok'
                  const canQuickConnect = choice.source === 'webhook' && choice.defaultDirection === 'inbound'
                  const action = needsWebhookKey(WEBHOOK_PROTOCOL_INFO[choice.defaultProtocol].keyMode) ? '수신 주소 만들기' : '바로 연결'
                  const isQuickBusy = quickConnectChoiceId === choice.id && busyStage !== null
                  const quickTargetLabel = target.kind === 'keeper'
                    ? `@${target.name}`
                    : target.kind === 'group'
                      ? (selectedGroup ? groupLabel(selectedGroup) : target.id)
                      : null
                  const quickLabel = quickTargetLabel ? `${action} (${quickTargetLabel})` : '수신 주소 만들기'
                  return html`
                    <div key=${choice.id} className="pb-wiz-card-shell">
                      <button
                        type="button"
                        className="pb-wiz-card"
                        data-testid=${`pb-wiz-choice-${choice.id}`}
                        disabled=${busyStage !== null}
                        onClick=${() => handleChooseTrigger(choice)}
                      >
                        <div className="pb-wiz-card-top">
                          <span className="pb-wh-proto-tag">${choice.category === 'http_webhook' ? 'HTTP 웹훅' : choice.category}</span>
                          <span className="pb-wh-badge" data-tone=${dirTone}>${dirLabel}</span>
                        </div>
                        <strong className="pb-wiz-card-title">${choice.label}</strong>
                        <p className="pb-wiz-card-desc">${choice.summary}</p>
                      </button>
                      ${canQuickConnect && html`
                        <div className="pb-wiz-card-foot">
                          <button
                            type="button"
                            className="pb-btn pb-btn--sm pb-btn--primary pb-wiz-quick-btn"
                            data-testid=${`pb-wiz-quick-${choice.id}`}
                            aria-label=${`${choice.shortLabel} ${quickLabel}`}
                            disabled=${pendingPatch || missingTarget || busyStage !== null || waitingForInventory}
                            onClick=${() => void handleQuickConnect(choice)}
                          >
                            <${Zap} size=${13} aria-hidden="true" />
                            ${isQuickBusy
                              ? busyStage
                              : quickLabel}
                          </button>
                        </div>
                      `}
                    </div>
                  `
                })}
              </div>
            `}
      </div>
    `
  }

  // ── Step 2: Single-Screen Minimal Setup ─────────────────────────────────────
  if (step === 2) {
    const protoInfo = webhookGuide(protocol, direction, customSender)
    const needsDestination = direction === 'outbound'
    const useProtocolGuide = selectedChoice.source === 'webhook' && !selectedChoice.example
    const needsIssuedKey = !needsDestination && needsWebhookKey(protoInfo.keyMode, customSender)
    const needsTolerance = direction === 'inbound' && protoInfo.toleranceMode !== 'forbidden'
    const endpoint = target.kind === 'keeper' ? `@${target.name}`
      : selectedGroup ? groupLabel(selectedGroup) : null
    // Routing changes retain an explicitly requested installation.
    // Keep edits to ownership, credentials or module fields on the new module.
    const pendingId = pendingInstallation?.requestedId
    const editDraft = (edit: (event: SyntheticEvent) => void) => (event: SyntheticEvent) => {
      if (pendingId) {
        setInstallReconcileNotice(`${pendingId} 확인 중 설정을 수정했습니다. 변경한 내용은 새 모듈에 유지됩니다.`)
      }
      setPendingInstallation(null)
      edit(event)
    }
    const editRoute = (edit: () => void) => pendingId ? edit : editDraft(edit)
    const willAutoEscalate = selectedDecl !== null && (!selectedDecl.enabled || !selectedDecl.operatorAuthority)

    return html`
      <form
        className="pb-wiz"
        data-testid="pb-trigger-wizard-step2"
        onSubmit=${(e: SyntheticEvent) => void handleSubmit(e)}
      >
        ${renderStepper()}

        <div className="pb-wiz-picked-bar">
          <button
            type="button"
            className="pb-btn pb-btn--sm pb-btn--quiet"
            disabled=${busyStage !== null}
            onClick=${handleResetToStep1}
          >
            <${ArrowLeft} size=${14} aria-hidden="true" /> 다른 트리거 고르기
          </button>
          <div className="pb-wiz-picked-meta">
            <strong>${useProtocolGuide ? protoInfo.label : selectedChoice.label}</strong>
            <span>${useProtocolGuide ? protoInfo.summary : selectedChoice.summary}</span>
          </div>
        </div>

        <label className="pb-wiz-field">
          <span>저장할 모듈</span>
          <select aria-label="저장할 모듈"
            value=${pendingId ?? (selectedDecl !== null ? targetInstallId : CREATE_NEW_INSTALLATION)}
            disabled=${busyStage !== null}
            onChange=${editDraft(e => {
              const nextId = (e.currentTarget as HTMLSelectElement).value
              setTargetInstallId(nextId)
              setInstallReconcileNotice(null)
              applyDefaultsForChoiceAndDirection(selectedChoice, direction, nextId, 'installation')
            })}
          >
            ${pendingId && !dynamicDecls.some(d => d.installationId === pendingId) && html`
              <option value=${pendingId} disabled>${pendingId} 확인 중…</option>
            `}
            ${dynamicDecls.map((d) => html`
              <option key=${d.installationId} value=${d.installationId}>
                ${d.installationId} (${d.runId} · ${d.bindings.length}개 연결)
              </option>
            `)}
            <option value=${CREATE_NEW_INSTALLATION}>
              + 새 모듈 만들기 (${uniqueId(selectedChoice.source === 'signal' ? 'signal-hub' : 'webhook-hub', new Set(declarations.map((d) => d.installationId)))})
            </option>
          </select>
        </label>

        ${selectedChoice.source === 'signal' && html`
          <span className="pb-wiz-hint">기기 신호를 받으려면 저장한 뒤 해당 컴퓨터에서 브리지를 실행하세요.</span>
        `}

        ${installReconcileNotice !== null && html`
          <div className="pb-wiz-status-banner" data-tone="info" role="status">${installReconcileNotice}</div>
        `}

        ${willAutoEscalate && html`
          <div className="pb-wiz-status-banner" data-tone="warn" role="status">
            <span>
              선택된 모듈 <code className="mono">${selectedDecl.installationId}</code> 는 현재
              ${!selectedDecl.enabled ? ' 비활성(enabled = false)' : ''}
              ${!selectedDecl.enabled && !selectedDecl.operatorAuthority ? ' · ' : ''}
              ${!selectedDecl.operatorAuthority ? ' operator_authority = false' : ''}
              상태입니다. 저장 시 모듈 전체에 활성화 및 운영자 권한이 함께 켜집니다.
            </span>
          </div>
        `}

        ${lockedKeeperCannotProvision && siblingIdentityLocked?.kind === 'keeper' && html`
          <div className="pb-wiz-status-banner" data-tone="warn" role="status">
            <span>
              선택된 모듈은 Keeper <code className="mono">@${siblingIdentityLocked.keeper}</code> 전용이며 현재 세션에서 키를 바로 등록할 수 없습니다. 새 설치 모듈로 분리하는 것을 권장합니다.
            </span>
            <button
              type="button"
              className="pb-btn pb-btn--sm pb-btn--primary"
              disabled=${busyStage !== null}
              onClick=${editDraft(() => {
                setTargetInstallId(CREATE_NEW_INSTALLATION)
                applyDefaultsForChoiceAndDirection(selectedChoice, direction, CREATE_NEW_INSTALLATION, 'installation')
              })}
            >
              새 설치 모듈로 분리
            </button>
          </div>
        `}

        ${selectedChoice.bidirectional && html`
          <div className="pb-wiz-section">
            <span className="pb-wiz-label">방향 선택</span>
            <div className="pb-wiz-chips" role="radiogroup" aria-label="웹훅 방향">
              <button
                type="button"
                role="radio"
                aria-checked=${direction === 'inbound'}
                className="pb-wh-tab"
                data-active=${direction === 'inbound' ? 'true' : 'false'}
                data-testid="pb-wiz-dir-inbound"
                disabled=${busyStage !== null}
                onClick=${editRoute(() => applyDefaultsForChoiceAndDirection(selectedChoice, 'inbound', targetInstallId, 'direction'))}
              >
                수신 · 외부 → MASC
              </button>
              <button
                type="button"
                role="radio"
                aria-checked=${direction === 'outbound'}
                className="pb-wh-tab"
                data-active=${direction === 'outbound' ? 'true' : 'false'}
                data-testid="pb-wiz-dir-outbound"
                disabled=${busyStage !== null}
                onClick=${editRoute(() => applyDefaultsForChoiceAndDirection(selectedChoice, 'outbound', targetInstallId, 'direction'))}
              >
                발신 · MASC → 외부
              </button>
            </div>
          </div>
        `}

        <div className="pb-wiz-section">
          <div className="pb-wiz-key-head">
            <span className="pb-wiz-label">
              ${direction === 'inbound'
                ? '신호를 받을 대상'
                : '완료 신호를 보낼 대상'}
            </span>
            ${keepers.length + groups.length > 8 && html`
              <input
                type="search"
                className="pb-wiz-target-filter"
                data-testid="pb-wiz-target-search"
                aria-label="Keeper 또는 그룹 검색"
                value=${targetQuery}
                placeholder=${`Keeper ${keepers.length} · 그룹 ${groups.length} 검색...`}
                disabled=${busyStage !== null}
                onInput=${(e: SyntheticEvent) => setTargetQuery((e.currentTarget as HTMLInputElement).value)}
                onKeyDown=${(e: ReactKeyboardEvent<HTMLInputElement>) => {
                  if (e.key === 'Enter') {
                    e.preventDefault()
                    return
                  }
                  if (e.key === 'Escape' && !isImeComposing(e) && targetQuery !== '') {
                    e.preventDefault()
                    e.stopPropagation()
                    setTargetQuery('')
                  }
                }}
              />
            `}
          </div>
          ${(() => {
            const q = targetQuery.trim().toLowerCase()
            const filteredKeepers = q === '' ? keepers : keepers.filter((k) => k.toLowerCase().includes(q))
            const filteredGroups = q === ''
              ? groups
              : groups.filter((g) => g.id.toLowerCase().includes(q) || g.name.toLowerCase().includes(q))
            const manyTargets = keepers.length + groups.length > 8
            return html`
              <div
                className=${manyTargets ? 'pb-wiz-chips pb-wiz-chips--scroll' : 'pb-wiz-chips'}
                role="radiogroup"
                aria-label="연결 대상 선택"
              >
                <button
                  type="button"
                  role="radio"
                  aria-checked=${target.kind === 'none'}
                  className="pb-wh-tab"
                  data-active=${target.kind === 'none' ? 'true' : 'false'}
                  data-testid="pb-wiz-target-none"
                  disabled=${busyStage !== null}
                  onClick=${editRoute(() => {
                    setUserPickedTarget(true)
                    setTarget({ kind: 'none' })
                  })}
                >
                  나중에 직접 연결
                </button>
                ${filteredKeepers.map((k) => {
                  const active = target.kind === 'keeper' && target.name === k
                  return html`
                    <button
                      key=${`keeper:${k}`}
                      type="button"
                      role="radio"
                      aria-checked=${active}
                      className="pb-wh-tab"
                      data-active=${active ? 'true' : 'false'}
                      data-testid=${`pb-wiz-target-keeper-${k}`}
                      disabled=${busyStage !== null}
                      onClick=${editRoute(() => {
                        setUserPickedTarget(true)
                        setTarget({ kind: 'keeper', name: k })
                      })}
                    >
                      Keeper @${k}
                    </button>
                  `
                })}
                ${filteredGroups.map((g) => {
                  const active = target.kind === 'group' && target.id === g.id
                  return html`
                    <button
                      key=${`group:${g.id}`}
                      type="button"
                      role="radio"
                      aria-checked=${active}
                      className="pb-wh-tab"
                      data-active=${active ? 'true' : 'false'}
                      data-testid=${`pb-wiz-target-group-${g.id}`}
                      disabled=${busyStage !== null}
                      onClick=${editRoute(() => {
                        setUserPickedTarget(true)
                        setTarget({ kind: 'group', id: g.id })
                      })}
                    >
                      그룹 · ${groupLabel(g)}
                    </button>
                  `
                })}
                ${q !== '' && filteredKeepers.length === 0 && filteredGroups.length === 0 && html`
                  <span className="pb-wiz-hint">"${targetQuery}" 에 맞는 Keeper나 그룹이 없습니다.</span>
                `}
              </div>
            `
          })()}

          ${direction === 'inbound' && target.kind === 'group' && html`
            <div className="pb-wiz-subrow">
              <span className="pb-wiz-hint">그룹 전달 방식:</span>
              <button
                type="button"
                className="pb-wh-tab"
                aria-pressed=${groupInPort === 'dispatch_one'}
                data-active=${groupInPort === 'dispatch_one' ? 'true' : 'false'}
                disabled=${busyStage !== null}
                onClick=${editRoute(() => setGroupInPort('dispatch_one'))}
              >1명 배정 (dispatch_one)</button>
              <button
                type="button"
                className="pb-wh-tab"
                aria-pressed=${groupInPort === 'broadcast'}
                data-active=${groupInPort === 'broadcast' ? 'true' : 'false'}
                disabled=${busyStage !== null}
                onClick=${editRoute(() => setGroupInPort('broadcast'))}
              >전원 깨우기 (broadcast)</button>
            </div>
          `}

          ${direction === 'outbound' && target.kind !== 'none' && html`
            <div className="pb-wiz-subrow">
              <span className="pb-wiz-hint">발신 시점:</span>
              <button
                type="button"
                className="pb-wh-tab"
                aria-pressed=${outboundEvent === 'turn_closed'}
                data-active=${outboundEvent === 'turn_closed' ? 'true' : 'false'}
                disabled=${busyStage !== null}
                onClick=${editRoute(() => setOutboundEvent('turn_closed'))}
              >턴 완료 시</button>
              <button
                type="button"
                className="pb-wh-tab"
                aria-pressed=${outboundEvent === 'task_submitted'}
                data-active=${outboundEvent === 'task_submitted' ? 'true' : 'false'}
                disabled=${busyStage !== null}
                onClick=${editRoute(() => setOutboundEvent('task_submitted'))}
              >작업 제출 시</button>
              <button
                type="button"
                className="pb-wh-tab"
                aria-pressed=${outboundEvent === 'all'}
                data-active=${outboundEvent === 'all' ? 'true' : 'false'}
                disabled=${busyStage !== null}
                onClick=${editRoute(() => setOutboundEvent('all'))}
              >모든 이벤트</button>
            </div>
          `}

          ${missingTarget && html`<span role="alert" className="pb-wiz-status-banner" data-testid="pb-wiz-target-unavailable" data-tone="warn">
            목록에서 사라진 대상입니다. 다른 대상을 고르거나 나중에 직접 연결하세요.
          </span>`}
          ${sharedInput && html`<span role="status" className="pb-wiz-status-banner" data-tone="warn">
            같은 포트의 연결은 배선을 공유합니다.
            ${selectedChoice.source === 'signal'
              ? '별도 경로가 필요하면 저장할 모듈에서 새 모듈 만들기를 선택하세요.'
              : '분리하려면 고급 설정에서 포트 이름을 바꾸세요.'}
          </span>`}
          ${plannedJacks !== null && !missingTarget && !pendingId && (() => {
            const targetTitle = endpoint ?? ''
            const triggerTitle = selectedChoice.shortLabel
            const portVal = portName.trim() || selectedChoice.defaultPort
            return renderWizardWireStage({
              dir: direction,
              leftTitle: direction === 'inbound' ? triggerTitle : targetTitle,
              leftSub: direction === 'inbound' ? `out.${portVal}` : `out.${outboundEvent}`,
              rightTitle: direction === 'inbound' ? targetTitle : triggerTitle,
              rightSub: direction === 'inbound'
                ? (target.kind === 'keeper' ? 'in.inbox' : `in.${groupInPort}`)
                : `in.act:${portVal}`,
              fromJack: plannedJacks.fromJack,
              toJack: plannedJacks.toJack,
              patchLabel: wirePatch ? wiringLabel(wirePatch) : null,
              testId: 'pb-wiz-route-preview',
            })
          })()}
        </div>

        ${selectedChoice.source === 'signal' && selectedChoice.argLabel && html`
          <label className="pb-wiz-field">
            <span className="pb-wiz-label">${selectedChoice.argLabel}</span>
            <input
              type="text"
              className="mono"
              data-testid="pb-wiz-signal-arg"
              value=${signalArg}
              placeholder=${selectedChoice.argDefault || '비워 두면 전체 감지'}
              disabled=${busyStage !== null}
              onInput=${editDraft(e => setSignalArg((e.currentTarget as HTMLInputElement).value))}
            />
          </label>
        `}

        ${needsDestination && html`
          <label className="pb-wiz-field">
            <span className="pb-wiz-label">발신 대상 HTTPS URL (필수)</span>
            <input
              type="url"
              className="mono"
              data-testid="pb-wiz-destination"
              value=${destination}
              placeholder=${protoInfo.destinationPlaceholder}
              required
              disabled=${busyStage !== null}
              onInput=${editDraft(e => setDestination((e.currentTarget as HTMLInputElement).value))}
            />
            ${isUrlTokenOutbound(direction, protocol) && html`
              <span className="pb-wiz-hint" data-testid="pb-wiz-url-token-note">
                Webhook URL 자체에 인증 토큰이 포함되어 있어 별도 서명 키 입력 없이 바로 연결됩니다.
              </span>
            `}
          </label>
        `}

        ${!isUrlTokenOutbound(direction, protocol) && html`
          <div className="pb-wiz-section">
            ${direction === 'inbound' && WEBHOOK_PROTOCOL_INFO[protocol].keyMode === 'mixed' && selectedChoice.source === 'webhook' && html`
              <label className="pb-wiz-hint">
                <input type="checkbox" checked=${customSender} data-testid="pb-wiz-custom-sender"
                  disabled=${busyStage !== null}
                  onChange=${editDraft(e => {
                    setCustomSender((e.currentTarget as HTMLInputElement).checked)
                    setShowSecret(false)
                    generateSecret(protocol)
                  })}
                />
                직접 만든 발신기에 MASC에서 생성한 공유 키 사용
              </label>
            `}
            <div className="pb-wiz-key-head">
              <span className="pb-wiz-label">
                <${KeyRound} size=${13} aria-hidden="true" />
                ${needsIssuedKey && !secretProvided ? '임시 서명 키 · 서비스에서 받은 키로 교체하세요' : '서명 키'}
              </span>
              <div className="pb-wiz-key-btns">
                <button
                  type="button"
                  className="pb-btn pb-btn--sm pb-btn--quiet"
                  disabled=${busyStage !== null}
                  onClick=${() => setShowSecret((v) => !v)}
                >
                  <${showSecret ? EyeOff : Eye} size=${13} aria-hidden="true" />
                  ${showSecret ? '숨기기' : '보기'}
                </button>
                <button
                  type="button"
                  className="pb-btn pb-btn--sm pb-btn--quiet"
                  disabled=${busyStage !== null}
                  onClick=${editDraft(() => generateSecret(protocol))}
                >
                  <${RefreshCw} size=${13} aria-hidden="true" /> ${needsIssuedKey ? '새 임시 키' : '새 랜덤 키'}
                </button>
              </div>
            </div>
            <input
              type=${showSecret ? 'text' : 'password'}
              className="pb-wiz-input mono"
              data-testid="pb-wiz-secret"
              aria-label="서명 키"
              value=${ephemeralSecret}
              placeholder=${protoInfo.keyPlaceholder}
              autoComplete="new-password"
              disabled=${busyStage !== null}
              onInput=${editDraft(enterSecret)}
            />
            <span className="pb-wiz-hint">${protoInfo.keyHint}</span>
            ${needsIssuedKey && !secretProvided && html`<p className="pb-wiz-hint">
              수신 주소가 먼저 필요하면 임시 키로 저장한 뒤 다음 화면에서 발급된 키를 등록하세요.
            </p>`}
            ${direction === 'inbound' && selectedChoice.source === 'webhook' && html`<details className="pb-wiz-guide">
              <summary>서비스 설정과 요청 형식</summary>
              <code>${protoInfo.headerSpec}</code>
              <ol>${(useProtocolGuide ? protoInfo.setupSteps : selectedChoice.setupSteps).map((step, i) => html`<li key=${i}>${step}</li>`)}</ol>
            </details>`}
          </div>
        `}

        <div className="pb-wiz-adv">
          <button
            type="button"
            className="pb-wiz-adv-toggle"
            data-testid="pb-wiz-advanced-toggle"
            aria-expanded=${advancedOpen}
            onClick=${() => setAdvancedOpen((v) => !v)}
          >
            <${advancedOpen ? ChevronDown : ChevronRight} size=${14} aria-hidden="true" />
            <span>고급 설정 · <code className="mono">${bindingId}</code> / <code className="mono">${portName}</code></span>
          </button>

          ${advancedOpen && html`
            <div className="pb-wiz-adv-grid">
              <label className="pb-wiz-field">
                <span>연결 ID (binding id)</span>
                <input
                  type="text"
                  className="mono"
                  value=${bindingId}
                  disabled=${busyStage !== null}
                  onInput=${editDraft(e => setBindingId((e.currentTarget as HTMLInputElement).value))}
                />
              </label>
              <label className="pb-wiz-field">
                <span>Patchbay 포트 이름</span>
                <input
                  type="text"
                  className="mono"
                  value=${portName}
                  disabled=${busyStage !== null}
                  onInput=${editDraft(e => setPortName((e.currentTarget as HTMLInputElement).value))}
                />
              </label>
              ${needsTolerance && html`
                <label className="pb-wiz-field">
                  <span>타임스탬프 허용 오차(초)</span>
                  <input
                    type="text"
                    className="mono"
                    value=${toleranceText}
                    disabled=${busyStage !== null}
                    onInput=${editDraft(e => setToleranceText((e.currentTarget as HTMLInputElement).value))}
                  />
                </label>
              `}
              <label className="pb-wiz-field">
                <span>키 소유 주체</span>
                <select
                  value=${siblingIdentityLocked?.kind ?? identityKind}
                  disabled=${busyStage !== null || siblingIdentityLocked !== null}
                  onChange=${editDraft(e => {
                    const val = (e.currentTarget as HTMLSelectElement).value
                    setIdentityKind(val === 'keeper' ? 'keeper' : 'installation')
                  })}
                >
                  <option value="installation">설치 공용 (운영자 즉시 키 등록)</option>
                  <option value="keeper">특정 Keeper 전용</option>
                </select>
              </label>
              ${(siblingIdentityLocked?.kind ?? identityKind) === 'keeper' && html`
                <label className="pb-wiz-field">
                  <span>소유 Keeper</span>
                  <input
                    type="text"
                    className="mono"
                    value=${siblingIdentityLocked?.kind === 'keeper' ? siblingIdentityLocked.keeper : identityKeeper}
                    disabled=${busyStage !== null || siblingIdentityLocked !== null}
                    onInput=${editDraft(e => setIdentityKeeper((e.currentTarget as HTMLInputElement).value))}
                  />
                </label>
              `}
              ${isUrlTokenOutbound(direction, protocol) && html`
                <label className="pb-wiz-field">
                  <span>호스트 승인 키 (자동 생성됨)</span>
                  <input
                    type=${showSecret ? 'text' : 'password'}
                    className="mono"
                    data-testid="pb-wiz-secret"
                    aria-label="서명 키"
                    value=${ephemeralSecret}
                    autoComplete="new-password"
                    disabled=${busyStage !== null}
                    onInput=${editDraft(enterSecret)}
                  />
                </label>
              `}
            </div>
          `}
        </div>

        ${formError !== null && html`
          <div className="ap-error" role="alert" data-testid="pb-wiz-error">${formError}</div>
        `}

        <div className="pb-wiz-foot">
          <span className="pb-wiz-hint">
            ${plannedJacks === null ? '아직 패치에 연결하지 않습니다. 대상은 나중에 고를 수 있습니다.' : '모듈과 서명 키를 저장하고 선택한 대상에 연결합니다.'}
          </span>
          <button
            type="submit"
            className="pb-btn pb-btn--sm pb-btn--primary"
            data-testid="pb-wiz-submit"
            disabled=${pendingPatch || missingTarget || busyStage !== null || waitingForInventory}
          >
            <${Sparkles} size=${14} aria-hidden="true" />
            ${busyStage ?? (waitingForInventory ? '모듈 불러오는 중…' : plannedJacks === null ? '모듈만 저장' : '연결 저장')}
          </button>
        </div>
      </form>
    `
  }

  // ── Step 3: Done + Instant Test + 1-Time Copyable Command & Checklist ───────
  if (completion === null) return null

  const cleanEphemeralSecret = completion.providerKeyPending ? '' : ephemeralSecret.trim()
  const rawEndpointUrl = completion.endpointPath !== null ? fullEndpointUrl(completion.endpointPath) : null
  const activePublicOrigin =
    completion.choice.source === 'webhook' && completion.direction === 'inbound'
      ? (tunnelStatus?.effectivePublicOrigin ?? null)
      : null
  const endpointUrl =
    completion.endpointPath !== null
      ? activePublicOrigin !== null
        ? `${activePublicOrigin}${completion.endpointPath}`
        : rawEndpointUrl
      : null
  const isLocal = endpointUrl !== null && isLocalhostUrl(endpointUrl)
  const localOrigin = (() => {
    if (!rawEndpointUrl) return null
    try { return new URL(rawEndpointUrl).origin } catch { return null }
  })()
  const tunnelCommand = localOrigin !== null ? `cloudflared tunnel --url ${shellSingleQuote(localOrigin)}` : null
  const installedTunnelProviders = tunnelStatus?.availableProviders.filter((p) => p.installed) ?? []

  // The script sends a Bearer token. Another protocol chosen in step 2 gets
  // the curl test that matches it instead.
  const appsScriptSample = completion.choice.example === 'apps_script' && completion.protocol === 'bearer_v1'
  const commandText = endpointUrl !== null
    ? completion.choice.signalKind !== undefined
      ? buildSignalBridgeCommand(
          completion.choice.signalKind,
          endpointUrl,
          completion.protocol,
          completion.signalArg,
          fillSecretInCmd
            ? {
                secret: cleanEphemeralSecret || undefined,
                inboundToken: ephemeralBridgeToken || undefined,
              }
            : undefined,
        )
      : appsScriptSample
        ? buildAppsScriptExample(endpointUrl, fillSecretInCmd ? (cleanEphemeralSecret || undefined) : undefined)
        : buildWebhookCurlExample(
            completion.protocol,
            endpointUrl,
            completion.toleranceSeconds,
            fillSecretInCmd ? (cleanEphemeralSecret || undefined) : undefined,
          )
    : null

  const wire = completion.wireOutcome
  const from = 'fromJack' in wire ? splitJackMarker(wire.fromJack, '.out.') : null
  const to = 'toJack' in wire ? splitJackMarker(wire.toJack, '.in.') : null
  const wireSummary = (() => {
    const w = completion.wireOutcome
    switch (w.state) {
      case 'saved':
        return w.patchEnabled
          ? { tone: 'ok' as const, text: `패치 "${w.patchName}" 에 케이블 자동 연결 & 저장 완료: ${w.fromJack} → ${w.toJack}` }
          : { tone: 'warn' as const, text: `패치 "${w.patchName}" 에 케이블을 저장했지만 현재 패치가 꺼져(enabled = false) 있습니다. 상단 패치 활성화 스위치를 켜야 신호가 전달됩니다 (${w.fromJack} → ${w.toJack}).` }
      case 'already_wired':
        if (w.unsavedDraft) {
          return {
            tone: 'warn' as const,
            text: `초안 "${w.patchName}" 에 케이블이 있지만 아직 저장되지 않았습니다 (${w.fromJack} → ${w.toJack}). 상단 저장 버튼을 눌러야 신호가 전달됩니다.`,
          }
        }
        return w.patchEnabled
          ? { tone: 'ok' as const, text: `패치 "${w.patchName}" 에 이미 연결되어 있습니다: ${w.fromJack} → ${w.toJack}` }
          : { tone: 'warn' as const, text: `패치 "${w.patchName}" 에 케이블은 이미 있지만 패치가 꺼져 있습니다. 활성화 스위치를 켜 주세요 (${w.fromJack} → ${w.toJack}).` }
      case 'draft_added':
        return {
          tone: 'warn' as const,
          text: `편집 중이던 "${w.patchName}" 초안에 케이블을 추가했습니다 (${w.fromJack} → ${w.toJack}). 상단 저장 버튼을 눌러 반영하세요.`,
        }
      case 'skipped':
        return { tone: 'info' as const, text: `Patchbay 잭(${completion.patchbayJack})이 준비됐습니다 (${w.reason}). 패치베이 캔버스에서 원하는 Keeper와 직접 이을 수 있습니다.` }
      case 'failed':
        return { tone: 'warn' as const, text: `트리거 잭은 준비됐지만 자동 케이블 연결은 건너뛰었습니다: ${w.message}` }
    }
  })()

  const completedGuide = completion.choice.source === 'webhook' && !completion.choice.example
    ? webhookGuide(completion.protocol, completion.direction, customSender) : completion.choice
  const endpointChanged = remoteReceipt !== null
    && !remoteReceipt.endpointUrl.startsWith(`${registrationOrigin}/`)
  const registrationActive = sameRegistration && remoteReceipt?.active === true && !endpointChanged
  const nextSteps = remoteReceipt === null ? completedGuide.setupSteps
    : !sameRegistration || endpointChanged
      ? ['이전 등록과 현재 선택이 다릅니다. 대상과 이벤트를 확인한 뒤 기존 등록을 관리하세요.']
      : registrationActive
        ? ['등록한 이벤트를 한 번 발생시키고 수신 기록과 연결된 대상의 기록을 확인하세요.']
        : ['서비스에서 기존 웹훅을 활성화한 뒤 이벤트를 보내고 수신 기록을 확인하세요.']
  return html`
    <div className="pb-wiz" data-testid="pb-trigger-wizard-done">
      ${renderStepper()}

      <div className="pb-wiz-done-banner" data-tone=${completion.keyProvisioned && !completion.providerKeyPending && wireSummary.tone === 'ok' ? 'ok' : 'warn'}>
        <${CheckCircle2} size=${18} aria-hidden="true" />
        <div className="pb-wiz-done-copy">
          <strong>
            ${completion.keyProvisioned && completion.providerKeyPending
              ? `${completion.choice.shortLabel} 수신 주소 생성됨 · 발급된 키 등록 필요`
              : completion.keyProvisioned ? `${completedGuide.label} 설정과 서명 키를 저장했습니다`
              : `${completedGuide.label} 선언은 저장됐지만 서명 키 등록이 필요합니다`}
          </strong>
          <span className="mono">
            모듈 ${completion.installationId} · ID ${completion.bindingId} · 잭 ${completion.patchbayJack}
          </span>
        </div>
        ${completion.direction === 'inbound' && completion.keyProvisioned && html`
          <button
            type="button"
            className="pb-btn pb-btn--sm pb-btn--primary"
            data-testid="pb-wiz-test-poke"
            aria-describedby="pb-wiz-test-note"
            disabled=${pokeBusy}
            onClick=${() => void handleTestPokeNow()}
          >
            <${Zap} size=${14} aria-hidden="true" />
            ${pokeBusy ? '신호 전송 중...' : '테스트 신호 보내기'}
          </button>
        `}
      </div>

      <a className="pb-wiz-history"
        href=${'#' + connectorTimelinePath({ kind: 'webhook', installation: completion.installationId, binding: completion.bindingId })}>
        이 연결의 타임라인 열기 →
      </a>

      ${completion.direction === 'inbound' && completion.keyProvisioned && html`
        <span id="pb-wiz-test-note" className="pb-wiz-hint">
          테스트 신호도 활성 패치에 전달되며 연결된 Keeper가 작업을 시작할 수 있습니다.
        </span>
      `}

      ${!completion.keyProvisioned && html`
        <div className="pb-wiz-status-banner" data-tone="warn" role="alert">
          <span>서명 키 등록 실패: ${completion.keyError ?? '알 수 없는 오류'}</span>
          <div className="pb-wiz-key-btns">
            ${completion.keyCanRetry && ephemeralSecret.trim() !== '' && html`
              <button
                type="button"
                className="pb-btn pb-btn--sm pb-btn--primary"
                disabled=${bindingWriteBusy}
                onClick=${() => void handleRetryProvisionKey()}
              >${retryKeyBusy ? '재시도 중...' : '서명 키 다시 저장'}</button>
            `}
            ${completion.identity.kind === 'keeper' && html`
              <a
                className="pb-btn pb-btn--sm pb-btn--quiet"
                href=${`#/keepers/${encodeURIComponent(completion.identity.keeper)}/config`}
              >
                Keeper Config에서 승인 →
              </a>
            `}
          </div>
        </div>
      `}

      <div className="pb-wiz-status-banner" data-tone=${wireSummary.tone} role="status" data-testid="pb-wiz-wire-status">
        <span>${wireSummary.text}</span>
        ${(wire.state === 'draft_added' || (wire.state === 'already_wired' && wire.unsavedDraft))
          && props.onSaveDraftPatch !== undefined
          && html`
            <button
              type="button"
              className="pb-btn pb-btn--sm pb-btn--primary"
              data-testid="pb-wiz-save-draft-patch"
              disabled=${patchActionBusy}
              onClick=${() => void handleInlinePatchAction('save_draft')}
            >${patchActionBusy ? '저장 중...' : '패치 지금 저장'}</button>
          `}
        ${((wire.state === 'saved' && !wire.patchEnabled)
          || (wire.state === 'already_wired' && !wire.unsavedDraft && !wire.patchEnabled))
          && props.onActivatePatch !== undefined
          && html`
            <button
              type="button"
              className="pb-btn pb-btn--sm pb-btn--primary"
              data-testid="pb-wiz-activate-patch"
              disabled=${patchActionBusy}
              onClick=${() => void handleInlinePatchAction('activate')}
            >${patchActionBusy ? '활성화 중...' : '패치 지금 켜기'}</button>
          `}
      </div>
      ${patchActionError !== null && html`<div className="ap-error" role="alert" data-testid="pb-wiz-patch-action-error">${patchActionError}</div>`}

      ${from !== null && to !== null && 'fromJack' in wire && renderWizardWireStage({
        dir: completion.direction,
        leftTitle: completion.direction === 'inbound' ? completion.choice.shortLabel : from[0],
        leftSub: `out.${from[1]}`,
        rightTitle: completion.direction === 'inbound' ? to[0] : completion.choice.shortLabel,
        rightSub: `in.${to[1]}`,
        fromJack: wire.fromJack,
        toJack: wire.toJack,
        patchLabel: wire.patchName,
      })}

      ${pokeReceipt !== null && html`
        <div className="pb-wiz-status-banner" data-tone="ok" role="status" data-testid="pb-wiz-poke-receipt">
          <span>
            ${pokeReceiptLabel(pokeReceipt)} · Keeper 실행 여부는 별도로 확인하세요. (event <code className="mono">${pokeReceipt.eventId}</code> · delivery <code className="mono">${pokeReceipt.deliveryId}</code>)
          </span>
          <div className="pb-wiz-key-btns">
            <button
              type="button"
              className="pb-btn pb-btn--sm pb-btn--quiet"
              data-testid="pb-wiz-inspect-poke-receipt"
              aria-expanded=${pokeEvidence !== null || pokeEvidenceBusy}
              onClick=${() => void handleTogglePokeEvidence()}
            >
              <${FileJson} size=${13} aria-hidden="true" />
              ${pokeEvidenceBusy ? '원문 읽는 중...' : pokeEvidence !== null ? '원문 닫기' : '원문 바로 확인'}
            </button>
            ${onOpenAdvancedTab !== undefined && html`
              <button
                type="button"
                className="pb-btn pb-btn--sm pb-btn--quiet"
                disabled=${pokeBusy || retryKeyBusy}
                onClick=${() => {
                  clearTransientFields()
                  onOpenAdvancedTab('logs')
                }}
              >
                수발신 기록 →
              </button>
            `}
          </div>
        </div>
      `}
      ${pokeEvidenceError !== null && html`<div className="ap-error" role="alert">${pokeEvidenceError}</div>`}
      ${pokeEvidence !== null && html`
        <div className="pb-wiz-box" data-testid="pb-wiz-poke-evidence">
          <${WebhookOutput} evidence=${pokeEvidence} className="pb-receipt-pre" />
        </div>`}
      ${pokeError !== null && html`<div className="ap-error" role="alert">${pokeError}</div>`}

      ${endpointUrl !== null && html`
        <div className="pb-wiz-box">
          <div className="pb-wiz-box-head">
            <span className="pb-wiz-label">수신 엔드포인트 URL</span>
            <button
              type="button"
              className="pb-btn pb-btn--sm pb-btn--quiet"
              onClick=${() => void copyText('수신 URL', endpointUrl)}
            ><${Copy} size=${13} aria-hidden="true" /> URL 복사</button>
          </div>
          <code className="pb-wiz-code-line mono" data-testid="pb-wiz-endpoint-url">${endpointUrl}</code>
          ${completion.choice.source === 'webhook' && completion.direction === 'inbound' && !tunnelLegacyUnsupported && tunnelStatus !== null && (isLocal || tunnelStatus.state === 'running' || tunnelStatus.state === 'starting' || tunnelStatus.effectiveSource === 'configured') && html`
            <div className="pb-wiz-tunnel-panel" data-testid="pb-wiz-tunnel-panel" data-state=${tunnelStatus.state}>
              ${tunnelStatus.state === 'running' && tunnelStatus.publicOrigin !== null && html`
                <div className="pb-wiz-tunnel-head">
                  <span className="pb-wiz-tunnel-badge" data-tone="ok">
                    <${CheckCircle2} size=${13} aria-hidden="true" />
                    공개 HTTPS 터널 실행 중 (${tunnelStatus.provider === 'tailscale_funnel' ? 'Tailscale Funnel' : 'Cloudflare Quick Tunnel'})
                  </span>
                  <button
                    type="button"
                    className="pb-btn pb-btn--sm pb-btn--quiet"
                    data-testid="pb-wiz-tunnel-stop"
                    disabled=${tunnelBusy}
                    onClick=${() => void handleStopTunnel()}
                  >${tunnelBusy ? '닫는 중...' : '터널 닫기'}</button>
                </div>
                <span className="pb-wiz-tunnel-scope">
                  안전 범위: 서명된 Webhook 수신(<code className="mono">${tunnelStatus.scope}</code>)만 허용하며 대시보드·MCP·관리 API는 차단합니다.
                </span>
              `}
              ${tunnelStatus.state !== 'running' && tunnelStatus.effectiveSource === 'configured' && tunnelStatus.effectivePublicOrigin !== null && html`
                <div className="pb-wiz-tunnel-head">
                  <span className="pb-wiz-tunnel-badge" data-tone="ok">
                    <${CheckCircle2} size=${13} aria-hidden="true" />
                    설정된 공개 HTTPS 주소(${tunnelStatus.effectivePublicOrigin})가 적용됐습니다.
                  </span>
                </div>
              `}
              ${tunnelStatus.state !== 'running' && tunnelStatus.effectiveSource === 'none' && html`
                <div className="pb-wiz-tunnel-head">
                  <span>외부 서비스(GitHub·Stripe·Slack·Linear)가 이 로컬 MASC로 이벤트를 보낼 수 있게 Webhook 전용 임시 HTTPS 주소를 1클릭으로 엽니다.</span>
                  ${installedTunnelProviders.length > 0 && html`
                    <div className="pb-wiz-tunnel-actions">
                      ${installedTunnelProviders.length > 1 && html`
                        <div className="pb-wiz-tunnel-providers" role="group" aria-label="터널 공급자 선택">
                          ${installedTunnelProviders.map((p) => html`
                            <button
                              key=${p.id}
                              type="button"
                              className="pb-wiz-chip"
                              data-active=${tunnelProvider === p.id ? 'true' : 'false'}
                              aria-pressed=${tunnelProvider === p.id}
                              disabled=${tunnelBusy}
                              onClick=${() => setTunnelProvider(p.id)}
                            >${p.label}</button>
                          `)}
                        </div>
                      `}
                      <button
                        type="button"
                        className="pb-btn pb-btn--sm pb-btn--primary"
                        data-testid="pb-wiz-tunnel-start"
                        disabled=${tunnelBusy || tunnelStatus.state === 'starting'}
                        onClick=${() => void handleStartTunnel()}
                      >
                        <${Link2} size=${13} aria-hidden="true" />
                        ${tunnelBusy || tunnelStatus.state === 'starting' ? 'HTTPS 터널 여는 중...' : '공개 HTTPS 터널 열기'}
                      </button>
                      ${tunnelStatus.state === 'starting' && html`
                        <button
                          type="button"
                          className="pb-btn pb-btn--sm pb-btn--quiet"
                          disabled=${tunnelLoading || tunnelBusy}
                          onClick=${() => void refreshTunnelStatus()}
                        >
                          <${RefreshCw} size=${12} aria-hidden="true" />
                          다시 확인
                        </button>
                        <button
                          type="button"
                          className="pb-btn pb-btn--sm pb-btn--quiet"
                          data-testid="pb-wiz-tunnel-stop"
                          disabled=${tunnelBusy}
                          onClick=${() => void handleStopTunnel()}
                        >중단</button>
                      `}
                    </div>
                  `}
                </div>
                ${installedTunnelProviders.length > 0
                  ? html`
                      <span className="pb-wiz-tunnel-scope">
                        안전 범위: 서명된 Webhook 수신(<code className="mono">${tunnelStatus.scope}</code>)만 통과시키며 대시보드·MCP·관리 API는 차단합니다.
                      </span>
                    `
                  : html`
                      <div className="pb-wiz-tunnel-missing" data-testid="pb-wiz-tunnel-missing">
                        <span>호스트 PATH에 터널 도구가 아직 없습니다. 설치 후 다시 확인하면 1클릭으로 열 수 있습니다:</span>
                        <div className="pb-wiz-tunnel-row">
                          ${tunnelStatus.availableProviders.map((p) => html`
                            <code key=${p.id} className="mono">${p.installHint}</code>
                          `)}
                          <button
                            type="button"
                            className="pb-btn pb-btn--sm pb-btn--quiet"
                            disabled=${tunnelLoading}
                            onClick=${() => void refreshTunnelStatus()}
                          >
                            <${RefreshCw} size=${12} aria-hidden="true" />
                            ${tunnelLoading ? '확인 중...' : '다시 확인'}
                          </button>
                        </div>
                        ${tunnelCommand !== null && html`
                          <div className="pb-wiz-tunnel-row">
                            <code className="mono">${tunnelCommand}</code>
                            <button
                              type="button"
                              className="pb-btn pb-btn--sm pb-btn--quiet"
                              onClick=${() => void copyText('터널 명령', tunnelCommand)}
                            ><${Copy} size=${12} aria-hidden="true" /> 복사</button>
                          </div>
                        `}
                      </div>
                    `}
              `}
              ${(tunnelError ?? tunnelStatus.lastError) !== null && html`
                <div className="ap-error" role="alert" data-testid="pb-wiz-tunnel-error">
                  ${tunnelError ?? tunnelStatus.lastError}
                </div>
              `}
            </div>
          `}
          ${isLocal && completion.choice.source === 'webhook' && tunnelCommand !== null && (tunnelLegacyUnsupported || tunnelStatus === null) && html`
            <div className="pb-wiz-tunnel-note">
              <span>외부 서비스(GitHub·Stripe·Slack 등)는 로컬 주소에 직접 접속할 수 없습니다. 터널을 열어 공개 HTTPS 주소를 연결하세요:</span>
              <div className="pb-wiz-tunnel-row">
                <code className="mono">${tunnelCommand}</code>
                <button
                  type="button"
                  className="pb-btn pb-btn--sm pb-btn--quiet"
                  onClick=${() => void copyText('터널 명령', tunnelCommand)}
                ><${Copy} size=${12} aria-hidden="true" /> 복사</button>
              </div>
            </div>
          `}
          ${completion.choice.source === 'webhook' && completion.direction === 'inbound' && !tunnelLegacyUnsupported && tunnelStatus === null && tunnelError !== null && html`
            <div className="ap-error" role="alert" data-testid="pb-wiz-tunnel-error">${tunnelError}</div>
          `}
        </div>
      `}

      ${supportsRemoteAutoRegister && !remoteLegacyUnsupported && (remoteTargets !== null || remoteLoading || remoteLoadError !== null) && (() => {
        const providerName = completion.protocol === 'github_v1' ? 'GitHub' : 'Linear'
        const hasPublicHttps = registrationOrigin !== null
        const hasCreds = (remoteTargets?.credentials.length ?? 0) > 0
        return html`
          <div className="pb-wiz-box pb-wiz-remote-box" data-testid="pb-wiz-remote-register">
            <div className="pb-wiz-box-head">
              <span className="pb-wiz-label">
                ${providerName}에 1클릭 자동 등록 (URL·서명 키 서버 직접 등록)
              </span>
              ${remoteLoading && html`<span className="pb-wiz-hint">대상 불러오는 중...</span>`}
            </div>
            ${remoteLoadError !== null && html`
              <div className="ap-error" role="alert">
                ${remoteLoadError}
                <button
                  type="button"
                  className="pb-btn pb-btn--sm"
                  data-testid="pb-wiz-remote-retry"
                  onClick=${() => void loadRemoteTargets(
                    completion.protocol,
                    completion.protocol === 'linear_v1' && remoteCredKey.startsWith('keeper:')
                      ? remoteCredKey.slice('keeper:'.length) : null,
                  )}
                >대상 다시 불러오기</button>
              </div>
            `}
            ${remoteReceipt !== null && html`
              <div className="pb-wiz-status-banner" data-tone=${registrationActive ? 'ok' : 'warn'} role="status" data-testid="pb-wiz-remote-receipt">
                <span>
                  ${registrationActive && html`<${CheckCircle2} size=${13} aria-hidden="true" />`}
                  ${!sameRegistration && '이전 등록 · '}${remoteReceipt.targetLabel} · Webhook <code className="mono">#${remoteReceipt.remoteId}</code>
                  ${!remoteReceipt.active
                    ? '비활성 상태입니다. 외부 서비스에서 활성화하세요.'
                    : endpointChanged
                      ? '등록된 주소와 현재 수신 주소가 다릅니다.'
                      : sameRegistration
                        ? '등록 완료'
                        : '현재 선택과 다릅니다.'}
                </span>
                ${remoteReceipt.manageUrl !== null && html`
                  <a
                    className="pb-btn pb-btn--sm pb-btn--quiet"
                    href=${remoteReceipt.manageUrl}
                    target="_blank"
                    rel="noopener noreferrer"
                  >${providerName} 설정에서 보기 ↗</a>
                `}
              </div>
            `}
            ${remoteTargets !== null && remoteTargets.supported && html`
              ${!hasPublicHttps && html`
                <div className="pb-wiz-tunnel-note" data-testid="pb-wiz-remote-needs-https">
                  <span>먼저 위의 <strong>공개 HTTPS 터널 열기</strong> 버튼을 눌러 공개 주소를 연결하면 ${providerName}에 바로 등록할 수 있습니다.</span>
                </div>
              `}
              ${!hasCreds && html`
                <div className="pb-wiz-hint" data-testid="pb-wiz-remote-no-creds">
                  ${completion.protocol === 'github_v1'
                    ? '사용할 GitHub 인증이 없습니다. runtime.toml [repositories] github_token_file을 설정하거나 Keeper Identity에서 GitHub 로그인을 연결하세요.'
                    : '사용할 Linear OAuth 인증이 없습니다. Keeper Identity에서 먼저 Linear를 연결하세요.'}
                </div>
              `}
              ${hasCreds && html`
                <form className="pb-wiz-remote-form" onSubmit=${(e: SyntheticEvent) => void handleSubmitRemoteRegister(e)}>
                  <div className="pb-wiz-remote-grid">
                    ${completion.protocol === 'github_v1' && html`
                      <div className="pb-wiz-field">
                        <span className="pb-wiz-label">대상 GitHub 저장소 (owner/repo)</span>
                        ${remoteTargets.repositories.length > 0 && html`
                          <select
                            className="pb-wiz-input"
                            aria-label="등록된 GitHub 저장소 선택"
                            data-testid="pb-wiz-remote-repo-select"
                            value=${remoteTargets.repositories.some((r) => r.slug === remoteRepoSlug) ? remoteRepoSlug : ''}
                            disabled=${remoteBusy}
                            onChange=${(e: SyntheticEvent) => {
                              const picked = (e.currentTarget as HTMLSelectElement).value
                              if (picked !== '') {
                                setRemoteRepoSlug(picked)
                                setRemoteError(null)
                              }
                            }}
                          >
                            <option value="">직접 입력...</option>
                            ${remoteTargets.repositories.map((r) => html`
                              <option key=${r.slug} value=${r.slug}>${r.slug}</option>
                            `)}
                          </select>
                        `}
                        <input
                          type="text"
                          className="pb-wiz-input mono"
                          aria-label="대상 GitHub 저장소 (owner/repo)"
                          data-testid="pb-wiz-remote-repo"
                          value=${remoteRepoSlug}
                          placeholder="owner/repo"
                          disabled=${remoteBusy}
                          onInput=${(e: SyntheticEvent) => {
                            setRemoteRepoSlug((e.currentTarget as HTMLInputElement).value)
                            setRemoteError(null)
                          }}
                        />
                      </div>
                    `}
                    ${completion.protocol === 'linear_v1' && html`
                      <div className="pb-wiz-field">
                        <span className="pb-wiz-label">Linear 구독 범위</span>
                        <div className="pb-wiz-tunnel-row">
                          <button
                            type="button"
                            className="pb-wiz-chip"
                            data-active=${remoteAllPublicTeams ? 'true' : 'false'}
                            aria-pressed=${remoteAllPublicTeams}
                            disabled=${remoteBusy}
                            onClick=${() => {
                              setRemoteAllPublicTeams(true)
                              setRemoteError(null)
                            }}
                          >모든 공개 팀</button>
                          <button
                            type="button"
                            className="pb-wiz-chip"
                            data-active=${!remoteAllPublicTeams ? 'true' : 'false'}
                            aria-pressed=${!remoteAllPublicTeams}
                            disabled=${remoteBusy || remoteTargets.teams.length === 0}
                            onClick=${() => {
                              setRemoteAllPublicTeams(false)
                              if (remoteTeamId === '' && remoteTargets.teams[0]) {
                                setRemoteTeamId(remoteTargets.teams[0].id)
                              }
                              setRemoteError(null)
                            }}
                          >특정 팀 선택</button>
                        </div>
                        ${remoteAllPublicTeams && html`
                          <span className="pb-wiz-hint">
                            이 워크스페이스의 모든 공개 팀에서 선택한 이벤트를 받습니다.
                          </span>
                        `}
                        ${!remoteAllPublicTeams && remoteTargets.teams.length > 0 && html`
                          <select
                            className="pb-wiz-input"
                            data-testid="pb-wiz-remote-team-select"
                            value=${remoteTeamId}
                            disabled=${remoteBusy}
                            onChange=${(e: SyntheticEvent) => {
                              setRemoteTeamId((e.currentTarget as HTMLSelectElement).value)
                              setRemoteError(null)
                            }}
                          >
                            ${remoteTeamId === '' && html`<option disabled value="">팀 선택</option>`}
                            ${remoteTargets.teams.map((t) => html`
                              <option key=${t.id} value=${t.id}>${t.key} · ${t.name}</option>
                            `)}
                          </select>
                        `}
                        ${remoteTargets.teamsError !== null && html`
                          <span className="pb-wiz-hint">팀 목록 조회 생략됨(${remoteTargets.teamsError}) — "모든 공개 팀"으로 등록할 수 있습니다.</span>
                        `}
                      </div>
                    `}
                    <label className="pb-wiz-field">
                      <span className="pb-wiz-label">사용할 인증</span>
                      <select
                        className="pb-wiz-input"
                        data-testid="pb-wiz-remote-credential"
                        value=${remoteCredKey}
                        disabled=${remoteBusy}
                        onChange=${(e: SyntheticEvent) => {
                          const nextKey = (e.currentTarget as HTMLSelectElement).value
                          setRemoteCredKey(nextKey)
                          setRemoteError(null)
                          if (completion.protocol === 'linear_v1' && nextKey.startsWith('keeper:')) {
                            void loadRemoteTargets('linear_v1', nextKey.slice('keeper:'.length))
                          }
                        }}
                      >
                        ${remoteTargets.credentials.map((c) => {
                          const key = remoteCredKeyOf(c)
                          return html`<option key=${key} value=${key}>${c.label}</option>`
                        })}
                      </select>
                    </label>
                  </div>
                  <div className="pb-wiz-field">
                    <span className="pb-wiz-label">
                      ${completion.protocol === 'github_v1' ? '수신할 이벤트' : '수신할 리소스'}
                    </span>
                    <div className="pb-wiz-remote-events">
                      ${remoteTargets.availableEvents.map((ev) => {
                        const active = remoteEvents.includes(ev)
                        return html`
                          <button
                            key=${ev}
                            type="button"
                            className="pb-wiz-chip"
                            data-active=${active ? 'true' : 'false'}
                            aria-pressed=${active}
                            disabled=${remoteBusy}
                            onClick=${() => handleToggleRemoteEvent(ev)}
                          >${ev}</button>
                        `
                      })}
                    </div>
                  </div>
                  <div className="pb-wiz-tunnel-head">
                    <span className="pb-wiz-tunnel-scope">
                      호스트에 저장된 서명 키를 서버에서 ${providerName} API로 직접 HTTPS 전송합니다 (브라우저를 거치지 않음).
                    </span>
                    <button
                      type="submit"
                      className="pb-btn pb-btn--sm pb-btn--primary"
                      data-testid="pb-wiz-remote-submit"
                      disabled=${!canSubmitRemote}
                    >
                      <${Zap} size=${13} aria-hidden="true" />
                      ${sameRegistration ? '이미 등록됨' : remoteBusy ? `${providerName}에 등록 중...` : `${providerName}에 바로 등록`}
                    </button>
                  </div>
                  ${remoteError !== null && html`
                    <div className="ap-error" role="alert" data-testid="pb-wiz-remote-error">${remoteError}</div>
                  `}
                </form>
              `}
            `}
          </div>
        `
      })()}

      ${completion.destination !== null && html`
        <div className="pb-wiz-box">
          <span className="pb-wiz-label">발신 대상 URL</span>
          <code className="pb-wiz-code-line mono">${completion.destination}</code>
        </div>
      `}

      ${!isUrlTokenOutbound(completion.direction, completion.protocol)
        && (cleanEphemeralSecret !== '' || (completion.direction === 'inbound' && completion.choice.source === 'webhook'))
        && html`
        <div className="pb-wiz-box">
          <div className="pb-wiz-box-head">
            <span className="pb-wiz-label">
              ${cleanEphemeralSecret !== ''
                ? '서명 키 · 이 화면을 닫으면 다시 볼 수 없습니다'
                : completion.providerKeyPending ? '서비스에서 발급한 서명 키' : '서명 키 관리'}
            </span>
            <div className="pb-wiz-key-btns">
              ${cleanEphemeralSecret !== '' && html`
                <button
                  type="button"
                  className="pb-btn pb-btn--sm pb-btn--quiet"
                  onClick=${() => void copyText('서명 키', cleanEphemeralSecret)}
                ><${Copy} size=${13} aria-hidden="true" /> 키 복사</button>
                <button
                  type="button"
                  className="pb-btn pb-btn--sm pb-btn--quiet"
                  data-testid="pb-wiz-clear-secret"
                  onClick=${clearTransientFields}
                ><${Trash2} size=${13} aria-hidden="true" /> 키 지우기</button>
              `}
              ${completion.direction === 'inbound' && completion.choice.source === 'webhook' && html`
                <button
                  type="button"
                  className="pb-btn pb-btn--sm pb-btn--quiet"
                  data-testid="pb-wiz-replace-secret-toggle"
                  aria-expanded=${replaceSecretOpen}
                  disabled=${bindingWriteBusy}
                  onClick=${() => {
                    if (replaceSecretOpen) {
                      setReplaceSecretOpen(false)
                      setReplaceSecretInput('')
                      setReplaceSecretVisible(false)
                      setReplaceSecretError(null)
                    } else {
                      setReplaceSecretOpen(true)
                      setReplaceSecretError(null)
                    }
                  }}
                >
                  <${KeyRound} size=${13} aria-hidden="true" />
                  ${replaceSecretOpen ? '교체 닫기' : '서명 키 변경'}
                </button>
              `}
            </div>
          </div>
          ${completion.direction === 'inbound' && completion.choice.source === 'webhook' && replaceSecretOpen && html`
            <form
              className="pb-wiz-replace-secret"
              data-testid="pb-wiz-replace-secret-form"
              onSubmit=${(e: SyntheticEvent) => void handleReplaceSecret(e)}
            >
              <span className="pb-wiz-hint">
                ${needsWebhookKey(WEBHOOK_PROTOCOL_INFO[completion.protocol].keyMode, customSender)
                  ? '서비스의 Signing Secret을 붙여 넣고 저장하세요. 기존 키를 대체합니다.'
                  : '외부 서비스에 이미 설정된 시크릿을 쓰려면 아래에 붙여 넣어 바로 교체하세요.'}
              </span>
              <div className="pb-wiz-tunnel-row">
                <input
                  type=${replaceSecretVisible ? 'text' : 'password'}
                  className="pb-wiz-input mono"
                  data-testid="pb-wiz-replace-secret-input"
                  aria-label="외부 서비스 서명 시크릿"
                  value=${replaceSecretInput}
                  placeholder=${WEBHOOK_PROTOCOL_INFO[completion.protocol].keyPlaceholder}
                  autoComplete="new-password"
                  disabled=${bindingWriteBusy}
                  onInput=${(e: SyntheticEvent) => {
                    setReplaceSecretInput((e.currentTarget as HTMLInputElement).value)
                    setReplaceSecretError(null)
                  }}
                />
                <button
                  type="button"
                  className="pb-btn pb-btn--sm pb-btn--quiet"
                  disabled=${bindingWriteBusy}
                  onClick=${() => setReplaceSecretVisible((v) => !v)}
                >
                  <${replaceSecretVisible ? EyeOff : Eye} size=${13} aria-hidden="true" />
                  ${replaceSecretVisible ? '숨기기' : '보기'}
                </button>
                <button
                  type="submit"
                  className="pb-btn pb-btn--sm pb-btn--primary"
                  data-testid="pb-wiz-replace-secret-submit"
                  disabled=${bindingWriteBusy || replaceSecretInput.trim() === ''}
                >${replaceSecretBusy ? '교체 중...' : '키 저장'}</button>
              </div>
              ${replaceSecretError !== null && html`
                <div className="ap-error" role="alert" data-testid="pb-wiz-replace-secret-error">${replaceSecretError}</div>
              `}
            </form>
          `}
        </div>
      `}

      ${commandText !== null && html`
        <div className="pb-wiz-box">
          <div className="pb-wiz-box-head">
            <span className="pb-wiz-label">
              ${completion.choice.signalKind !== undefined
                ? '터미널 실행 명령 (Signal Trigger 브리지)'
                : appsScriptSample
                  ? 'Apps Script 에 붙여 넣을 코드'
                  : '바로 테스트할 수 있는 curl 명령'}
            </span>
            <button
              type="button"
              className="pb-btn pb-btn--sm pb-btn--quiet"
              onClick=${() => void copyText(appsScriptSample ? 'Apps Script 코드' : '실행 명령', commandText)}
            ><${Copy} size=${13} aria-hidden="true" /> ${appsScriptSample ? '코드 복사' : '명령 복사'}</button>
          </div>
          ${cleanEphemeralSecret !== '' && html`
            <label className="pb-wiz-optin">
              <input
                type="checkbox"
                data-testid="pb-wiz-fill-secret"
                checked=${fillSecretInCmd}
                onChange=${(e: SyntheticEvent) => setFillSecretInCmd((e.currentTarget as HTMLInputElement).checked)}
              />
              <span>방금 만든 키·토큰을 아래 명령에 채워 넣기 (화면 공유 중에는 꺼 두세요)</span>
            </label>
          `}
          <pre className="pb-sig-cmd" data-testid="pb-wiz-command"><code>${commandText}</code></pre>
        </div>
      `}

      <div className="pb-wiz-box">
        <span className="pb-wiz-label">다음에 이렇게 쓰세요</span>
        <ol className="pb-wiz-checklist">
          ${nextSteps.map((line, i) => html`<li key=${i}>${line}</li>`)}
        </ol>
      </div>

      <div className="pb-wiz-foot">
        <button
          type="button"
          className="pb-btn pb-btn--sm pb-btn--quiet"
          data-testid="pb-wiz-add-another"
          disabled=${pokeBusy || bindingWriteBusy}
          onClick=${handleResetToStep1}
        >
          다른 트리거 또 추가하기
        </button>
        ${onOpenAdvancedTab !== undefined && html`
          <button
            type="button"
            className="pb-btn pb-btn--sm pb-btn--quiet"
            disabled=${pokeBusy || bindingWriteBusy}
            onClick=${() => {
              clearTransientFields()
              onOpenAdvancedTab(completion.choice.source === 'signal' ? 'signals' : 'webhooks')
            }}
          >
            상세 관리 탭에서 보기 →
          </button>
        `}
      </div>
    </div>
  `
}
