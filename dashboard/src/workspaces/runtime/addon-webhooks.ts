/**
 * Webhook connector inventory, protocol catalog, credential
 * status, client-side validation, cryptographic signing key generation,
 * curl test snippet generation, and write-only key provisioning for both
 * Add-ons (`GET /api/v1/lane-addons/webhooks`,
 * `POST /api/v1/lane-addons/webhook-credentials`) and Keeper Config
 * (`GET /api/v1/keepers/:keeper/webhooks`,
 * `POST /api/v1/keepers/:keeper/webhook-credentials`).
 *
 * Key bytes are write-only: nothing read from the server ever carries a secret,
 * and submitted keys are never cached or logged.
 */

import { apiGet, apiMutate, type ApiError } from '../../core'
import { err, ok, type Result } from '../../lib/result'
import {
  describeWireType,
  expectNullableStringField,
  expectRequiredArrayField,
  expectRequiredRecordField,
  expectRequiredStringField,
  expectStringElements,
  expectWireRecord,
} from '../../lib/wire-decode'
import { inJack, moduleAddrKey, outJack } from '../../lib/patchbay-address'
import type { DeclarationDocument } from './addon-declaration'
import {
  type RootFieldChange,
  type WebhookChange,
  type WebhookCondition,
  type WebhookFork,
  type WebhookIdentity,
  type WebhookProtocol,
  type WebhookSpec,
} from './addon-inputs'

import { decodeEventKey, draftEventKey } from './webhook-event-key'
import { contextDraft, decodeTurnContext, readTurnContext, type ContextDraft, type TurnContext } from './webhook-turn-context'
import { decodeCondition, readConditionRows, type ConditionDraft } from './webhook-condition'
export { webhookConditionLabel } from './webhook-condition'
import { WEBHOOK_PROTOCOLS, WEBHOOK_PROTOCOL_INFO, webhookGuide } from './webhook-protocols'
export {
  WEBHOOK_PROTOCOLS, WEBHOOK_PROTOCOL_INFO, WEBHOOK_QUICK_PRESETS, webhookDefaults, webhookSupports,
  DEFAULT_STANDARD_TOLERANCE_SECONDS, needsWebhookKey, freeWebhookPort, uniqueWebhookName, webhookGuide, webhookKeyPrompt, webhookTolerance,
  type WebhookPresetTemplate,
} from './webhook-protocols'

export const LANE_ADDON_WEBHOOKS_PATH = '/api/v1/lane-addons/webhooks'
export const INSTALLATION_WEBHOOK_CREDENTIAL_PATH = '/api/v1/lane-addons/webhook-credentials'
export const WEBHOOK_POKE_PATH = '/api/v1/lane-addons/webhook-poke'
export const WEBHOOK_TUNNEL_STATUS_PATH = '/api/v1/lane-addons/webhook-tunnel'
export const WEBHOOK_TUNNEL_START_PATH = '/api/v1/lane-addons/webhook-tunnel/start'
export const WEBHOOK_TUNNEL_STOP_PATH = '/api/v1/lane-addons/webhook-tunnel/stop'
export const WEBHOOK_REMOTE_TARGETS_PATH = '/api/v1/lane-addons/webhook-remote/targets'
export const WEBHOOK_REMOTE_REGISTER_PATH = '/api/v1/lane-addons/webhook-remote/register'

export function isDynamicWebhookPackage(packageId: string): boolean {
  return packageId === 'webhook' || packageId === 'signal-triggers'
}

const WEBHOOK_KEY_BYTES = 32
const STANDARD_KEY_MIN_BYTES = 24
const STANDARD_KEY_MAX_BYTES = 64

export const WEBHOOK_CREDENTIAL_STATUSES = [
  'ready',
  'missing',
  'needs_reapproval',
  'invalid_key',
  'identity_unavailable',
  'operator_authority_required',
  'declaration_disabled',
  'storage_unavailable',
] as const

export type WebhookCredentialStatus = (typeof WEBHOOK_CREDENTIAL_STATUSES)[number]

export interface CredentialStatusDisplay {
  readonly label: string
  readonly tone: 'ok' | 'warn' | 'err'
  readonly detail: string
}

export const WEBHOOK_CREDENTIAL_STATUS_INFO: Readonly<Record<WebhookCredentialStatus, CredentialStatusDisplay>> = {
  ready: {
    label: '호스트 키 저장됨',
    tone: 'ok',
    detail: '호스트에 키를 저장하고 선언을 승인했습니다. 외부 서비스의 등록 상태는 별도로 확인하세요.',
  },
  missing: {
    label: '키 미설정',
    tone: 'err',
    detail: '서명 키가 아직 등록되지 않았습니다. 수신 요청은 503으로 거부되고 발신은 실행되지 않습니다.',
  },
  needs_reapproval: {
    label: '재승인 필요',
    tone: 'warn',
    detail: '선언의 대상 주소·프로토콜·시크릿 이름이 바뀌어 소유자가 키를 다시 저장해 승인해야 합니다.',
  },
  invalid_key: {
    label: '키 형식 오류',
    tone: 'err',
    detail: '저장된 키가 프로토콜 형식과 맞지 않습니다. 새 키를 저장해 교체하세요.',
  },
  identity_unavailable: {
    label: 'Keeper 미인정',
    tone: 'err',
    detail: '대상 Keeper가 등록되지 않았거나 소유자가 비활성 상태입니다.',
  },
  operator_authority_required: {
    label: '운영자 권한 필요',
    tone: 'warn',
    detail: 'Webhook 연결은 선언에 operator_authority = true가 켜져 있어야 동작합니다.',
  },
  declaration_disabled: {
    label: '선언 꺼짐',
    tone: 'warn',
    detail: '선언이 enabled = false 상태입니다. 선언을 켜면 키를 사용할 수 있습니다.',
  },
  storage_unavailable: {
    label: '저장소 오류',
    tone: 'err',
    detail: '호스트 시크릿 저장소에 접근할 수 없습니다. 디렉터리 권한을 확인하세요.',
  },
}

export interface WebhookBindingInventory {
  readonly id: string
  readonly identity: WebhookIdentity
  readonly direction: 'inbound' | 'outbound'
  readonly port: string
  readonly destination: string | null
  readonly endpointPath: string | null
  readonly patchbayJack: string
  readonly protocol: WebhookProtocol
  readonly secretName: string
  readonly timestampToleranceSeconds: number | null
  /** Empty when the connection declares no condition. */
  readonly deliverWhen: WebhookCondition
  /** JSON Pointers. Empty when each delivery without an ID is a new event. */
  readonly eventKey: readonly string[]
  readonly turnContext?: TurnContext | null
  readonly fork?: WebhookFork | null
  readonly credentialStatus: WebhookCredentialStatus
  readonly canProvision: boolean
}

export interface WebhookDeclarationInventory {
  readonly installationId: string
  readonly runId: string
  readonly packageId: string
  readonly manifestPath: string | null
  readonly fileName: string
  readonly sourcePath: string
  readonly sourceRevision: string
  readonly enabled: boolean
  readonly operatorAuthority: boolean
  readonly forbidsBindingSources: boolean
  readonly forbidsBindingRecords: boolean
  readonly allowDynamicPorts: boolean
  readonly availableOutputs: readonly string[]
  readonly availableActions: readonly string[]
  readonly bindings: readonly WebhookBindingInventory[]
}

export type WebhookEditorChange = WebhookChange | Extract<RootFieldChange, { kind: 'set_operator_authority' }>
export type WebhookSource = Pick<WebhookDeclarationInventory, 'installationId' | 'fileName' | 'sourcePath' | 'sourceRevision'>

export function webhookSelectionKey(source: WebhookSource) {
  return JSON.stringify([source.installationId, source.sourcePath, source.sourceRevision])
}

// Match the freshly read file against the selection that supplied this
// action, even when a different file now has the same installation ID.
export function matchesWebhookSource(file: DeclarationDocument, selection: WebhookSource) {
  return file.sourcePath === selection.sourcePath && file.fileName === selection.fileName
    && (file.installationId === undefined || file.installationId === selection.installationId)
    && file.sourceRevision === selection.sourceRevision
}

export function changedWebhookNotice(change: WebhookEditorChange) {
  const target = 'webhookId' in change ? 'Webhook ' + change.webhookId : 'Webhook 권한'
  return `파일이 그사이 바뀌어서 ${target} 변경을 중단했습니다. 바뀐 내용을 확인하고 다시 시도해 주세요.`
}

// Identifies the request which supplied the currently visible declarations.
// A partial inventory can confirm a revision, but cannot prove removal.
export interface WebhookInventoryRead extends Pick<WebhookInventoryPayload, 'complete'> {
  readonly id: number
}

export interface WebhookInventoryPayload {
  readonly complete: boolean
  readonly declarations: readonly WebhookDeclarationInventory[]
}

export interface KeeperWebhookConnection {
  readonly installationId: string
  readonly runId: string
  readonly fileName: string
  readonly sourcePath: string
  readonly sourceRevision: string
  readonly enabled: boolean
  readonly operatorAuthority: boolean
  readonly bindingId: string
  readonly direction: 'inbound' | 'outbound'
  readonly port: string
  readonly destination: string | null
  readonly endpointPath: string | null
  readonly patchbayJack: string
  readonly protocol: WebhookProtocol
  readonly secretName: string
  readonly timestampToleranceSeconds: number | null
  /** Empty when the connection declares no condition. */
  readonly deliverWhen: WebhookCondition
  readonly turnContext?: TurnContext | null
  readonly credentialStatus: WebhookCredentialStatus
  readonly canProvision: boolean
}

export interface KeeperWebhooksPayload {
  readonly keeper: string
  readonly complete: boolean
  readonly connections: readonly KeeperWebhookConnection[]
}

declare const webhookKey: unique symbol

/** A signing key as the server stores it. `parseWebhookKey` reads it from what was typed. */
export type WebhookKey = string & { readonly [webhookKey]: true }

export interface ProvisionWebhookKeyRequest {
  readonly installationId: string
  readonly bindingId: string
  readonly expectedSourceRevision: string
  readonly key: WebhookKey
  /** Recovery can create an absent credential, never replace an existing one. */
  readonly createOnly?: boolean
}

export interface ProvisionWebhookKeyReceipt {
  readonly state: 'provisioned'
  readonly installationId: string
  readonly bindingId: string
}

/** One complete JSON value from the test form. Keep its spelling because
 *  parsing and re-encoding 5e4 or 50000.0 would turn it into an integer. */
class PokePayload {
  constructor(readonly json: string) {}
}

export function parsePokePayload(typed: string): Result<PokePayload | undefined, string> {
  const json = typed.trim()
  if (json === '') return ok(undefined)
  try {
    JSON.parse(json)
    return ok(new PokePayload(json))
  } catch {
    return err('전송할 페이로드가 올바른 JSON 형식이 아닙니다.')
  }
}

export interface PokeWebhookRequest {
  readonly expectedSourceRevision: string
  readonly installationId: string
  readonly bindingId: string
  readonly payload?: PokePayload | Readonly<Record<string, unknown>>
}

/** A test signal is retained as one, with no delivery ID: only its event names it. */
export interface PokeWebhookReceipt {
  readonly eventId: string
  readonly state: 'retained' | 'already_retained'
  /** False when the payload does not meet the connection's `deliver_when`: no cable rings. */
  readonly offered: boolean
}

/** The ingress receipt precedes routing and any Keeper turn. */
export function pokeReceiptLabel(receipt: PokeWebhookReceipt): string {
  if (!receipt.offered) return '신호 기록 · 전달 조건에 안 맞아 케이블로 보내지 않음'
  switch (receipt.state) {
    case 'retained': return '신호 접수'
    case 'already_retained': return '이미 접수된 신호'
  }
}

/** A test signal is a real delivery an active patch can act on, so a poke
 *  button's first press only arms it. This is what it says until the second. */
export const POKE_ARMED_LABEL = '한 번 더 누르면 보냅니다 · 작업이 시작됩니다'

export type WebhookTunnelProviderId = 'cloudflared' | 'tailscale_funnel'
export type WebhookTunnelState = 'stopped' | 'starting' | 'running'
export type WebhookTunnelEffectiveSource = 'tunnel' | 'configured' | 'none'

export interface WebhookTunnelProviderAvailability {
  readonly id: WebhookTunnelProviderId
  readonly label: string
  readonly installed: boolean
  readonly installHint: string
}

export interface WebhookTunnelStatus {
  readonly state: WebhookTunnelState
  readonly provider: WebhookTunnelProviderId | null
  readonly publicOrigin: string | null
  readonly configuredPublicOrigin: string | null
  readonly effectivePublicOrigin: string | null
  readonly effectiveSource: WebhookTunnelEffectiveSource
  readonly localTarget: string | null
  readonly startedAt: number | null
  readonly lastError: string | null
  readonly scope: string
  readonly availableProviders: readonly WebhookTunnelProviderAvailability[]
}

export type RemoteWebhookProvider = 'github' | 'linear'

export interface RemoteWebhookRepoOption {
  readonly slug: string
  readonly name: string
  readonly id: string
}

/** Who registers: the server with its own repository token, or a Keeper with its login. */
export type RemoteWebhookCredential =
  | { readonly kind: 'repositories_token' }
  | { readonly kind: 'keeper'; readonly keeper: string }

export type RemoteWebhookCredentialOption = RemoteWebhookCredential & { readonly label: string }

export interface RemoteLinearTeamOption {
  readonly id: string
  readonly key: string
  readonly name: string
}

export interface RemoteWebhookTargets {
  readonly supported: boolean
  readonly provider: RemoteWebhookProvider | null
  readonly protocol: string
  readonly publicOrigin: string | null
  readonly repositories: readonly RemoteWebhookRepoOption[]
  readonly credentials: readonly RemoteWebhookCredentialOption[]
  /** A login that `credentials` leaves out because it could not be read. */
  readonly credentialsError: string | null
  readonly defaultEvents: readonly string[]
  readonly availableEvents: readonly string[]
  readonly teams: readonly RemoteLinearTeamOption[]
  readonly teamsError: string | null
}

export type RemoteWebhookRegistrationRequest =
  | {
      readonly provider: 'github'
      readonly installationId: string
      readonly bindingId: string
      readonly expectedSourceRevision: string
      readonly repoSlug: string
      readonly credential: RemoteWebhookCredential
      readonly events: readonly string[]
    }
  | ({
      readonly provider: 'linear'
      readonly installationId: string
      readonly bindingId: string
      readonly expectedSourceRevision: string
      readonly credentialKeeper: string
      readonly resourceTypes: readonly string[]
      readonly label?: string | null
    } & (
      | { readonly allPublicTeams: true; readonly teamId?: never }
      | { readonly allPublicTeams: false; readonly teamId: string }
    ))

export interface RemoteWebhookRegistrationReceipt {
  readonly provider: RemoteWebhookProvider
  readonly remoteId: string
  readonly targetLabel: string
  readonly endpointUrl: string
  readonly events: readonly string[]
  readonly active: boolean
  readonly manageUrl: string | null
}

export type SignalTriggerKind =
  | 'udp'
  | 'osc'
  | 'tcp'
  | 'unix'
  | 'port_knock'
  | 'websocket'
  | 'mqtt'
  | 'sse'
  | 'audio_freq'
  | 'midi'
  | 'bluetooth'
  | 'thunderbolt_usb'
  | 'serial_uart'
  | 'fs_watch'
  | 'net_presence'
  | 'call_poke'
  | 'cron_pulse'
  | 'git_watch'
  | 'stdin_pipe'
  | 'http_poll'
  | 'process_watch'
  | 'power_battery'

export type SignalTriggerCategory =
  | '소켓/네트워크'
  | '실시간 스트림/IoT'
  | '오디오/MIDI'
  | '하드웨어/OS'
  | '개발/시스템'
  | '호출/타이머'

export const SIGNAL_TRIGGER_CATEGORIES: readonly SignalTriggerCategory[] = [
  '소켓/네트워크',
  '실시간 스트림/IoT',
  '오디오/MIDI',
  '하드웨어/OS',
  '개발/시스템',
  '호출/타이머',
]

export interface SignalTriggerTransportInfo {
  readonly id: SignalTriggerKind
  readonly label: string
  readonly shortLabel: string
  readonly category: SignalTriggerCategory
  readonly defaultBindingId: string
  readonly defaultPort: string
  readonly summary: string
  readonly examples: readonly string[]
  readonly defaultArgLabel: string
  readonly defaultArgValue: string
}

export const SIGNAL_TRIGGER_TRANSPORTS: readonly SignalTriggerTransportInfo[] = [
  {
    id: 'udp',
    label: 'UDP / Wake-on-LAN',
    shortLabel: 'UDP/WoL',
    category: '소켓/네트워크',
    defaultBindingId: 'udp-in',
    defaultPort: 'udp',
    summary: 'UDP 데이터그램·JSON·텍스트·Wake-on-LAN 매직 패킷을 받아 Patchbay에 신호를 보냅니다.',
    examples: ['UDP 소켓', 'Wake-on-LAN', 'IoT 센서', 'syslog'],
    defaultArgLabel: '바인드 주소 (HOST:PORT)',
    defaultArgValue: '127.0.0.1:9100',
  },
  {
    id: 'port_knock',
    label: '포트 노킹 · 소켓 시도',
    shortLabel: '포트노크',
    category: '소켓/네트워크',
    defaultBindingId: 'port-knock',
    defaultPort: 'port_knock',
    summary: '단일 포트 TCP/UDP 연결 시도(빈 SYN/nc -z) 또는 비밀 포트 시퀀스 노킹을 감지합니다.',
    examples: ['소켓 연결 시도', '포트 노킹', 'nc -z', '방화벽 시그널'],
    defaultArgLabel: 'HOST:PORT1[,PORT2,PORT3]',
    defaultArgValue: '127.0.0.1:7001,7002,7003',
  },
  {
    id: 'tcp',
    label: 'TCP Raw 소켓',
    shortLabel: 'TCP',
    category: '소켓/네트워크',
    defaultBindingId: 'tcp-in',
    defaultPort: 'tcp',
    summary: '줄바꿈 구분 JSON·텍스트 TCP 연결 시도를 즉시 Patchbay 이벤트로 전달합니다.',
    examples: ['nc / telnet', '임베디드 보드', '커스텀 데몬'],
    defaultArgLabel: 'TCP 바인드 주소 (HOST:PORT)',
    defaultArgValue: '127.0.0.1:9101',
  },
  {
    id: 'unix',
    label: 'Unix 도메인 소켓',
    shortLabel: 'Unix',
    category: '소켓/네트워크',
    defaultBindingId: 'unix-in',
    defaultPort: 'unix',
    summary: '소유자 전용(0600) AF_UNIX 로컬 소켓에서 스크립트·git hook·Hammerspoon의 신호를 받습니다.',
    examples: ['AF_UNIX', 'socat', 'git hook', 'Hammerspoon'],
    defaultArgLabel: '소켓 파일 경로 (소유자 전용 폴더 권장)',
    defaultArgValue: './.masc/signal-trigger.sock',
  },
  {
    id: 'net_presence',
    label: 'Wi-Fi SSID · 호스트 프레즌스',
    shortLabel: 'Wi-Fi/Net',
    category: '소켓/네트워크',
    defaultBindingId: 'net-presence',
    defaultPort: 'net_presence',
    summary: 'Wi-Fi SSID 변경(출근/귀가) 또는 LAN 호스트/NAS의 온라인·오프라인 전환을 감지합니다.',
    examples: ['Wi-Fi 전환', 'NAS 온라인', '서버 다운 감지', '호스트 핑'],
    defaultArgLabel: '감시 대상 (wifi 또는 HOST:PORT)',
    defaultArgValue: 'wifi',
  },
  {
    id: 'websocket',
    label: 'WebSocket (RFC 6455)',
    shortLabel: 'WebSocket',
    category: '실시간 스트림/IoT',
    defaultBindingId: 'ws-in',
    defaultPort: 'websocket',
    summary: '순수 RFC 6455 WebSocket 서버로 OBS·Home Assistant·로컬 앱·CLI 클라이언트의 실시간 프레임을 수신합니다.',
    examples: ['ws:// / wss://', 'OBS', 'Home Assistant', '로컬 앱/CLI'],
    defaultArgLabel: 'WebSocket 바인드 주소 (HOST:PORT)',
    defaultArgValue: '127.0.0.1:9103',
  },
  {
    id: 'mqtt',
    label: 'MQTT 3.1.1 IoT 브로커',
    shortLabel: 'MQTT',
    category: '실시간 스트림/IoT',
    defaultBindingId: 'mqtt-in',
    defaultPort: 'mqtt',
    summary: 'Mosquitto·Home Assistant·Zigbee2MQTT·ESP32 브로커 토픽(+/# 와일드카드)을 구독해 메시지를 받습니다.',
    examples: ['Mosquitto', 'Zigbee2MQTT', 'ESP32/Tasmota', '스마트홈 센서'],
    defaultArgLabel: '브로커와 토픽 (HOST:PORT TOPIC)',
    defaultArgValue: '127.0.0.1:1883 home/#',
  },
  {
    id: 'sse',
    label: 'SSE 이벤트 스트림 구독',
    shortLabel: 'SSE',
    category: '실시간 스트림/IoT',
    defaultBindingId: 'sse-in',
    defaultPort: 'sse',
    summary: 'HTTP text/event-stream(SSE)을 자동 재연결로 구독해 실시간 스트림 이벤트를 Patchbay로 전달합니다.',
    examples: ['EventSource', 'n8n 스트림', 'CI 릴레이', '실시간 알림'],
    defaultArgLabel: 'SSE 스트림 URL',
    defaultArgValue: 'http://127.0.0.1:8080/events',
  },
  {
    id: 'audio_freq',
    label: '오디오 주파수(Hz) · DTMF',
    shortLabel: '주파수 Hz',
    category: '오디오/MIDI',
    defaultBindingId: 'audio-freq',
    defaultPort: 'audio_freq',
    summary: 'Goertzel DFT로 특정 주파수(Hz)·초음파(18.5kHz)·DTMF 키패드 톤·박수/피크를 감지합니다.',
    examples: ['440 / 1000 / 18500 Hz', 'DTMF 0-9*#', '박수/피크(-20dB)'],
    defaultArgLabel: '감지 주파수 (Hz, dtmf, 또는 -20dB)',
    defaultArgValue: '1000',
  },
  {
    id: 'osc',
    label: 'OSC (Open Sound Control)',
    shortLabel: 'OSC',
    category: '오디오/MIDI',
    defaultBindingId: 'osc-in',
    defaultPort: 'osc',
    summary: '신스·DAW·터치 컨트롤러가 보내는 OSC 1.0 패킷(/address + args)을 읽습니다.',
    examples: ['TouchOSC', 'Max/MSP', 'Ableton', 'SuperCollider'],
    defaultArgLabel: 'OSC 바인드 주소 (HOST:PORT)',
    defaultArgValue: '127.0.0.1:9000',
  },
  {
    id: 'midi',
    label: 'MIDI 건반 · 패드 · RTP-MIDI',
    shortLabel: 'MIDI',
    category: '오디오/MIDI',
    defaultBindingId: 'midi-in',
    defaultPort: 'midi',
    summary: 'MIDI 1.0(Note On/Off·CC·Program Change) 및 Apple Network RTP-MIDI 신호를 받습니다.',
    examples: ['MIDI 패드', '건반 C4', 'CC 노브', 'Apple RTP-MIDI'],
    defaultArgLabel: 'MIDI UDP 바인드 주소 (HOST:PORT)',
    defaultArgValue: '127.0.0.1:5004',
  },
  {
    id: 'bluetooth',
    label: '블루투스 기기 감지',
    shortLabel: 'Bluetooth',
    category: '하드웨어/OS',
    defaultBindingId: 'bluetooth-in',
    defaultPort: 'bluetooth',
    summary: 'macOS system_profiler / Linux bluetoothctl로 블루투스 기기 연결·해제를 감지합니다.',
    examples: ['AirPods', 'BLE 키보드', '근접 연결/해제'],
    defaultArgLabel: '기기 이름 필터 (선택)',
    defaultArgValue: '',
  },
  {
    id: 'thunderbolt_usb',
    label: '선더볼트 · USB 핫플러그',
    shortLabel: 'TB/USB',
    category: '하드웨어/OS',
    defaultBindingId: 'thunderbolt-usb',
    defaultPort: 'thunderbolt_usb',
    summary: '선더볼트 독·모니터·오디오 인터페이스·USB·YubiKey 탈착 이벤트를 감지합니다.',
    examples: ['Thunderbolt Dock', 'USB-C', '오디오 인터페이스', 'YubiKey'],
    defaultArgLabel: '기기 이름 필터 (선택)',
    defaultArgValue: '',
  },
  {
    id: 'serial_uart',
    label: '시리얼 · UART · Arduino',
    shortLabel: 'Serial/UART',
    category: '하드웨어/OS',
    defaultBindingId: 'serial-in',
    defaultPort: 'serial_uart',
    summary: 'POSIX termios 직렬 포트로 Arduino·ESP32·NFC/바코드 스캐너·물리 버튼 신호를 직접 읽습니다.',
    examples: ['Arduino/ESP32', 'USB 시리얼', 'NFC 리더', '물리 스위치'],
    defaultArgLabel: '디바이스 경로[@보레이트]',
    defaultArgValue: '/dev/cu.usbmodem1101@115200',
  },
  {
    id: 'fs_watch',
    label: '파일시스템 변경 감시',
    shortLabel: '파일 감시',
    category: '하드웨어/OS',
    defaultBindingId: 'fs-watch',
    defaultPort: 'fs_watch',
    summary: '지정한 폴더의 파일 생성·수정·삭제를 심볼릭 링크 탈출 차단과 함께 감지해 잭을 울립니다.',
    examples: ['다운로드 폴더', '드롭존', '로그/산출물 생성'],
    defaultArgLabel: '감시 폴더 경로',
    defaultArgValue: './inbox',
  },
  {
    id: 'call_poke',
    label: 'Call · Twilio · 즉시 찌르기',
    shortLabel: 'Call/Poke',
    category: '호출/타이머',
    defaultBindingId: 'call-poke',
    defaultPort: 'call_poke',
    summary: 'Twilio 전화/SMS·Apple 단축어·로컬 HTTP 호출 또는 찌르기 버튼으로 Patchbay에 신호를 보냅니다.',
    examples: ['전화 Call (Twilio)', 'Apple Shortcuts', 'Siri', '1클릭 찌르기'],
    defaultArgLabel: '로컬 HTTP 리슨 주소',
    defaultArgValue: '127.0.0.1:9102',
  },
  {
    id: 'cron_pulse',
    label: '크론 · 주기 펄스 · 리듬',
    shortLabel: 'Cron/Pulse',
    category: '호출/타이머',
    defaultBindingId: 'cron-pulse',
    defaultPort: 'cron_pulse',
    summary: '5필드 크론 표현식(*/5 * * * *) 또는 지정한 초 간격에 맞춰 신호를 보냅니다.',
    examples: ['*/5 * * * *', '0 9 * * 1-5', '30초 하트비트', '정기 점검'],
    defaultArgLabel: '5필드 크론 또는 간격(초)',
    defaultArgValue: '*/5 * * * *',
  },
  {
    id: 'git_watch',
    label: '로컬 Git 커밋 · 브랜치 · 태그 감시',
    shortLabel: 'Git 감시',
    category: '개발/시스템',
    defaultBindingId: 'git-watch',
    defaultPort: 'git_watch',
    summary: '외부 웹훅·터널 없이 로컬 Git 저장소의 새 커밋·브랜치 전환·태그 생성을 감지합니다.',
    examples: ['git commit', '브랜치 전환', '릴리즈 태그', '로컬 자동 리뷰'],
    defaultArgLabel: '로컬 Git 저장소 경로',
    defaultArgValue: '.',
  },
  {
    id: 'stdin_pipe',
    label: '로그 스트림 · 파이프 패턴 매칭',
    shortLabel: '로그/파이프',
    category: '개발/시스템',
    defaultBindingId: 'stdin-pipe',
    defaultPort: 'stdin_pipe',
    summary: 'tail -f·빌드 로그·임의 명령 출력을 파이프로 연결해 지정 정규식(ERROR|FATAL 등)과 일치하는 줄을 감지합니다.',
    examples: ['tail -f app.log', 'ERROR|FATAL', '서버 장애 감지', 'stdout 파이프'],
    defaultArgLabel: '감지할 정규식 패턴',
    defaultArgValue: 'ERROR|FATAL',
  },
  {
    id: 'http_poll',
    label: '웹 · API · RSS 변경 / 다운 감지',
    shortLabel: 'HTTP 감시',
    category: '개발/시스템',
    defaultBindingId: 'http-poll',
    defaultPort: 'http_poll',
    summary: '지정한 HTTP/HTTPS URL의 상태 코드 변화(다운/복구)나 본문 SHA-256 변경(RSS·API 업데이트)을 감지합니다.',
    examples: ['헬스체크 다운', 'RSS/Atom 피드', 'JSON API 변경', '배포 완료 확인'],
    defaultArgLabel: '감시할 HTTP/HTTPS URL',
    defaultArgValue: 'https://status.example.com/health',
  },
  {
    id: 'process_watch',
    label: '빌드 · 프로세스 시작 / 종료 감지',
    shortLabel: '프로세스',
    category: '개발/시스템',
    defaultBindingId: 'process-watch',
    defaultPort: 'process_watch',
    summary: 'dune·pytest·docker·xcodebuild·ffmpeg 같은 긴 작업 프로세스의 시작과 종료를 감지합니다.',
    examples: ['dune build 완료', 'docker/pytest', 'ffmpeg 인코딩', '장기 배치 종료'],
    defaultArgLabel: '감시할 프로세스 이름',
    defaultArgValue: 'dune',
  },
  {
    id: 'power_battery',
    label: '전원 AC · 배터리 임계치 감지',
    shortLabel: '전원/배터리',
    category: '개발/시스템',
    defaultBindingId: 'power-battery',
    defaultPort: 'power_battery',
    summary: '노트북 전원 어댑터 연결·해제 또는 배터리가 지정 퍼센트 이하로 내려갈 때 신호를 보냅니다.',
    examples: ['충전기 연결/해제', '배터리 20% 이하', 'macOS pmset', 'Linux power_supply'],
    defaultArgLabel: '저전력 알림 기준(%)',
    defaultArgValue: '20',
  },
]

const SIGNAL_TRANSPORT_BY_PORT: ReadonlyMap<string, SignalTriggerTransportInfo> = new Map(
  SIGNAL_TRIGGER_TRANSPORTS.map((tr) => [tr.defaultPort, tr]),
)

export function signalTransportLabelForPort(port: string): string | null {
  return SIGNAL_TRANSPORT_BY_PORT.get(port)?.shortLabel ?? null
}

// The declaration stores the output and binding ID. The chosen wizard card
// is not persisted, so creation and reopening must use this same projection.
export function signalTransportForBinding(
  binding: Pick<WebhookBindingInventory, 'id' | 'port' | 'direction'>,
): SignalTriggerTransportInfo | null {
  if (binding.direction !== 'inbound') return null
  return SIGNAL_TRANSPORT_BY_PORT.get(binding.port)
    ?? SIGNAL_TRIGGER_TRANSPORTS.find((transport) => transport.defaultBindingId === binding.id)
    ?? null
}

export function signalArgumentError(kind: SignalTriggerKind, raw: string): string | null {
  const value = raw.trim()
  if (value === '') return null
  if (kind === 'power_battery' && (!/^\d+$/.test(value) || Number(value) < 1 || Number(value) > 99)) {
    return '배터리 알림 기준을 1~99 사이의 정수로 입력하세요.'
  }
  if (kind === 'cron_pulse' && value.split(/\s+/).length !== 5
    && (!/^\d+(?:\.\d+)?$/.test(value) || !Number.isFinite(Number(value)) || Number(value) < 1)) {
    return '실행 주기를 1초 이상으로 입력하거나 다섯 필드의 크론 표현식을 입력하세요.'
  }
  if (kind === 'net_presence' && value.toLowerCase() !== 'wifi') {
    const port = /:\s*(\d+)$/.exec(value)?.[1]
    if (port === undefined || Number(port) > 65535) return 'wifi 또는 호스트:포트를 입력하세요.'
  }
  if (kind === 'serial_uart' && value.lastIndexOf('@') > 0) {
    const baud = value.slice(value.lastIndexOf('@') + 1).trim()
    if (!/^\d+$/.test(baud) || !Number.isSafeInteger(Number(baud)) || Number(baud) <= 0) {
      return '장치 경로 뒤에 @와 양의 정수로 된 전송 속도를 입력하세요.'
    }
  }
  if (kind === 'audio_freq' && value.toLowerCase() !== 'dtmf') {
    const peak = /^(-\d+(?:\.\d+)?)\s*(?:db)?$/i.exec(value)
    if (peak !== null && Number.isFinite(Number(peak[1])) && Number(peak[1]) < 0) return null
    if (!/^\d+(?:\.\d+)?$/.test(value) || Number(value) <= 0 || Number(value) >= 48000 / 2) {
      return '주파수는 0보다 크고 24000 미만인 Hz 숫자로 입력하세요. DTMF와 음수 dB도 지원합니다.'
    }
  }
  if (kind === 'http_poll' || kind === 'sse') {
    try {
      const url = new URL(value)
      const authority = /^https?:\/\/([^/?#]+)/i.exec(value)?.[1]
      if (authority && !authority.includes('@') && !/[\s\\]/.test(value)
        && url.hostname && url.port !== '0' && !url.hash) return null
    } catch { /* report the invalid input below */ }
    return '사용자 정보와 프래그먼트가 없는 HTTP 또는 HTTPS 주소를 입력하세요.'
  }
  return null
}

function sanitizeShellArg(value: string): string {
  return value.replace(/[\x00-\x1f\x7f]/g, '').trim()
}

function shellQuote(value: string): string {
  return `'${sanitizeShellArg(value).replace(/'/g, "'\\''")}'`
}

export interface SignalBridgeCommandOptions {
  readonly secret?: string
  readonly inboundToken?: string
}

export function generateBridgeToken(): string {
  const bytes = new Uint8Array(16)
  globalThis.crypto.getRandomValues(bytes)
  return Array.from(bytes, (b) => b.toString(16).padStart(2, '0')).join('')
}

/** What `masc-addon-worker signal-hub` reads for one route. The secrets stand in the environment. */
function signalRoute(route: {
  readonly id: string
  readonly kind: SignalTriggerKind
  readonly endpointUrl: string
  readonly protocol: WebhookProtocol
  readonly arg: string
  readonly secretEnv: string
  readonly inboundTokenEnv: string | null
}): Record<string, string> {
  // A pattern may start or end with a space.
  const arg = route.kind === 'stdin_pipe' && route.arg.trim() !== ''
    ? route.arg.replace(/[\x00-\x1f\x7f]/g, '')
    : sanitizeShellArg(route.arg)
  return {
    id: route.id,
    kind: route.kind,
    url: sanitizeShellArg(route.endpointUrl),
    protocol: WEBHOOK_PROTOCOL_INFO[route.protocol].inboundSupported ? route.protocol : 'masc_v1',
    secret_env: route.secretEnv,
    ...(route.inboundTokenEnv !== null ? { inbound_token_env: route.inboundTokenEnv } : {}),
    arg: arg || SIGNAL_TRANSPORT_BY_PORT.get(route.kind)!.defaultArgValue,
  }
}

function needsInboundToken(kind: SignalTriggerKind): boolean {
  return kind === 'websocket' || kind === 'call_poke'
}

/** A command that sends one signal to the route, for the kinds that another program can send. */
function signalTestCommand(kind: SignalTriggerKind, arg: string, inboundToken: string): string | null {
  const send = (what: string, ...rest: readonly string[]) =>
    ['masc-addon-worker signal-send', what, ...rest.map((one) => shellQuote(one))].join(' ')
  switch (kind) {
    case 'udp':
    case 'tcp':
    case 'unix':
      return send(kind, arg, `{"hello":"${kind}"}`)
    case 'osc':
      return send('osc', arg, '/masc/wake', '440', '0.9', 'go')
    case 'midi':
      return send('midi', arg, 'note_on', '1', '60', '127')
    case 'mqtt': {
      const [broker = '127.0.0.1:1883', topic = 'home/#'] = arg.split(/\s+/)
      return send('mqtt', broker, topic.replace(/#$/, 'test').replace(/\+/g, 'room1'), '{"motion":true}')
    }
    case 'websocket':
      return `MASC_SIGNAL_HTTP_TOKEN=${shellQuote(inboundToken)} ${send('websocket', `ws://${arg}`, '{"hello":"ws"}')}`
    case 'call_poke':
      return `curl -X POST -H ${shellQuote(`Authorization: Bearer ${inboundToken}`)} ${shellQuote(`http://${arg}/call`)} -d 'CallSid=CA01&CallStatus=ringing'`
    case 'port_knock': {
      const colon = arg.lastIndexOf(':')
      const host = arg.slice(0, Math.max(colon, 0)).trim().replace(/^\[(.*)\]$/, '$1') || '127.0.0.1'
      const ports = arg.slice(colon + 1).split(',').map((port) => port.trim())
      return ports.map((port) => `nc -z -- ${shellQuote(host)} ${shellQuote(port)}`).join(' && ')
    }
    case 'sse':
    case 'audio_freq':
    case 'bluetooth':
    case 'thunderbolt_usb':
    case 'serial_uart':
    case 'fs_watch':
    case 'net_presence':
    case 'cron_pulse':
    case 'git_watch':
    case 'stdin_pipe':
    case 'http_poll':
    case 'process_watch':
    case 'power_battery':
      return null
  }
}

export function buildSignalBridgeCommand(
  kind: SignalTriggerKind,
  endpointUrl: string,
  protocol: WebhookProtocol,
  argValue: string,
  options?: SignalBridgeCommandOptions,
): string {
  const problem = signalArgumentError(kind, argValue)
  if (problem !== null) throw new Error(problem)
  const secret = sanitizeShellArg(options?.secret ?? '') || '<저장한-키>'
  const inboundToken = sanitizeShellArg(options?.inboundToken ?? '') || '<로컬-토큰>'
  const inboundTokenEnv = needsInboundToken(kind) ? 'MASC_SIGNAL_HTTP_TOKEN' : null
  const route = signalRoute({
    id: kind, kind, endpointUrl, protocol, arg: argValue, secretEnv: 'MASC_WEBHOOK_SECRET', inboundTokenEnv,
  })
  const environment = [
    `MASC_WEBHOOK_SECRET=${shellQuote(secret)}`,
    ...(inboundTokenEnv !== null ? [`${inboundTokenEnv}=${shellQuote(inboundToken)}`] : []),
  ].join(' ')
  const command = `${environment} masc-addon-worker signal-hub \\\n  --routes ${shellQuote(JSON.stringify([route]))}`
  const test = signalTestCommand(kind, route.arg!, inboundToken)
  if (kind === 'stdin_pipe') return `tail -f ./app.log | ${command}`
  return test !== null ? `${command}\n# 테스트: ${test}` : command
}

export interface SignalHubBundleRoute {
  readonly id: string
  readonly kind: SignalTriggerKind
  readonly endpointUrl: string
  readonly protocol: WebhookProtocol
  readonly arg: string
}

function makeUniqueEnvName(prefix: string, rawId: string, taken: Set<string>): string {
  const stem = rawId.toUpperCase().replace(/[^A-Z0-9]+/g, '_').replace(/^_+|_+$/g, '') || 'ROUTE'
  const base = `${prefix}_${/^[0-9]/.test(stem) ? `R_${stem}` : stem}`
  let name = base
  let n = 2
  while (taken.has(name)) {
    name = `${base}_${n}`
    n += 1
  }
  taken.add(name)
  return name
}

function makeUniqueRouteId(rawId: string, taken: Set<string>): string {
  const base =
    sanitizeShellArg(rawId)
      .replace(/[^A-Za-z0-9._-]+/g, '-')
      .replace(/^-+|-+$/g, '') || 'route'
  let id = base
  let n = 2
  while (taken.has(id)) {
    id = `${base}-${n}`
    n += 1
  }
  taken.add(id)
  return id
}

/**
 * Build a single-process `masc-addon-worker signal-hub --config -` command that launches multiple
 * bound Signal Triggers concurrently while keeping every signing secret out
 * of the JSON manifest (referenced strictly via environment variable names).
 */
export function buildSignalHubBundleCommand(routes: readonly SignalHubBundleRoute[]): string {
  const usable = routes.filter((r) => r.kind !== 'stdin_pipe')
  const skippedStdin = routes.length - usable.length
  if (usable.length === 0) {
    return skippedStdin > 0
      ? '# stdin_pipe는 파이프 입력 전용이라 개별 실행 명령을 사용해 주세요.'
      : '# 연결된 시그널 트리거가 없습니다.'
  }
  const takenIds = new Set<string>()
  const takenEnv = new Set<string>()
  const envExports: string[] = []
  const jsonRoutes = usable.map((route) => {
    const problem = signalArgumentError(route.kind, route.arg)
    if (problem !== null) throw new Error(problem)
    const safeId = makeUniqueRouteId(route.id, takenIds)
    const secretEnv = makeUniqueEnvName('MASC_SECRET', safeId, takenEnv)
    envExports.push(`${secretEnv}=${shellQuote(`<${safeId}-저장한-키>`)}`)
    const inboundTokenEnv = needsInboundToken(route.kind)
      ? makeUniqueEnvName('MASC_TOKEN', safeId, takenEnv)
      : null
    if (inboundTokenEnv !== null) {
      envExports.push(`${inboundTokenEnv}=${shellQuote(`<${safeId}-로컬-토큰>`)}`)
    }
    return signalRoute({ ...route, id: safeId, secretEnv, inboundTokenEnv })
  })

  const payloadJson = JSON.stringify({ routes: jsonRoutes }, null, 2)
  let delimiter = 'MASC_HUB_JSON'
  while (payloadJson.includes(delimiter)) {
    delimiter = `${delimiter}_EOF`
  }
  const lines: string[] = []
  if (skippedStdin > 0) {
    lines.push('# 참고: stdin_pipe는 파이프 입력 전용이라 묶음 실행에서 제외됐습니다 (개별 명령 사용).')
  }
  lines.push(
    ...envExports.map((line) => `${line} \\`),
    `masc-addon-worker signal-hub --config - <<'${delimiter}'`,
    payloadJson,
    delimiter,
  )
  return lines.join('\n')
}

function expectBooleanField(record: Record<string, unknown>, field: string, context: string): boolean {
  const value = record[field]
  if (typeof value !== 'boolean') {
    throw new Error(`${context}: "${field}" 필드는 필수 boolean입니다 (${describeWireType(value)} 수신).`)
  }
  return value
}

function expectOptionalBooleanField(record: Record<string, unknown>, field: string, fallback: boolean, context: string): boolean {
  const value = record[field]
  if (value === undefined) return fallback
  if (typeof value !== 'boolean') {
    throw new Error(`${context}: "${field}" 필드는 boolean 이어야 합니다 (${describeWireType(value)} 수신).`)
  }
  return value
}

function expectOptionalStringField(record: Record<string, unknown>, field: string, context: string): string | null {
  const value = record[field]
  if (value === undefined || value === null) return null
  if (typeof value !== 'string') {
    throw new Error(`${context}: "${field}" 필드는 문자열이나 null 이어야 합니다 (${describeWireType(value)} 수신).`)
  }
  return value
}

function expectNullableIntField(record: Record<string, unknown>, field: string, context: string): number | null {
  const value = record[field]
  if (value === null) return null
  if (typeof value !== 'number' || !Number.isSafeInteger(value)) {
    throw new Error(`${context}: "${field}" 필드는 정수나 null 이어야 합니다 (${describeWireType(value)} 수신).`)
  }
  return value
}

function decodeDirection(raw: string, context: string): 'inbound' | 'outbound' {
  if (raw === 'inbound' || raw === 'outbound') return raw
  throw new Error(`${context}: 알 수 없는 Webhook 방향 "${raw}"입니다.`)
}

function decodeProtocol(raw: string, context: string): WebhookProtocol {
  const found = WEBHOOK_PROTOCOLS.find((p) => p === raw)
  if (found !== undefined) return found
  throw new Error(`${context}: 알 수 없는 Webhook 프로토콜 "${raw}"입니다.`)
}

function decodeCredentialStatus(raw: string, context: string): WebhookCredentialStatus {
  const found = WEBHOOK_CREDENTIAL_STATUSES.find((status) => status === raw)
  if (found === undefined) {
    throw new Error(`${context}: 알 수 없는 Webhook 키 상태 "${raw}"입니다.`)
  }
  return found
}

function decodeIdentity(raw: unknown, context: string): WebhookIdentity {
  const rec = expectWireRecord(raw, context)
  const kind = expectRequiredStringField(rec, 'kind', context)
  if (kind === 'installation') return { kind: 'installation' }
  if (kind === 'keeper') {
    return { kind: 'keeper', keeper: expectRequiredStringField(rec, 'keeper', context) }
  }
  throw new Error(`${context}: 알 수 없는 Webhook 소유 주체 "${kind}"입니다.`)
}

function decodeFork(raw: unknown, context: string): WebhookFork | null {
  if (raw === null || raw === undefined) return null
  const fields = expectWireRecord(raw, context)
  const kind = expectRequiredStringField(fields, 'kind', context)
  const guest = expectRequiredStringField(fields, 'guest', context)
  if (kind !== 'radio_panel' || !isSafeWebhookComponent(guest) ||
      Object.keys(fields).some(key => key !== 'kind' && key !== 'guest')) {
    throw new Error(`${context}의 패널 초대 설정을 읽을 수 없습니다.`)
  }
  return { kind, guest }
}

function decodeBindingInventory(raw: unknown, context: string): WebhookBindingInventory {
  const rec = expectWireRecord(raw, context)
  return {
    id: expectRequiredStringField(rec, 'id', context),
    identity: decodeIdentity(expectRequiredRecordField(rec, 'identity', context), `${context}.identity`),
    direction: decodeDirection(expectRequiredStringField(rec, 'direction', context), context),
    port: expectRequiredStringField(rec, 'port', context),
    destination: expectNullableStringField(rec, 'destination', context),
    endpointPath: expectNullableStringField(rec, 'endpoint_path', context),
    patchbayJack: expectRequiredStringField(rec, 'patchbay_jack', context),
    protocol: decodeProtocol(expectRequiredStringField(rec, 'protocol', context), context),
    secretName: expectRequiredStringField(rec, 'secret_name', context),
    timestampToleranceSeconds: expectNullableIntField(rec, 'timestamp_tolerance_seconds', context),
    deliverWhen: decodeCondition(expectRequiredRecordField(rec, 'deliver_when', context), context),
    eventKey: decodeEventKey(rec, context),
    turnContext: decodeTurnContext(rec.turn_context, context),
    fork: decodeFork(rec.fork, `${context}.fork`),
    credentialStatus: decodeCredentialStatus(expectRequiredStringField(rec, 'credential_status', context), context),
    canProvision: expectBooleanField(rec, 'can_provision', context),
  }
}

export function decodeWebhookInventoryPayload(raw: unknown, context = `GET ${LANE_ADDON_WEBHOOKS_PATH}`): WebhookInventoryPayload {
  const rec = expectWireRecord(raw, context)
  return {
    complete: expectBooleanField(rec, 'complete', context),
    declarations: expectRequiredArrayField(rec, 'declarations', context).map((item, idx) => {
      const path = `${context} declarations[${idx}]`
      const d = expectWireRecord(item, path)
      const packageId = expectRequiredStringField(d, 'package_id', path)
      return {
        installationId: expectRequiredStringField(d, 'installation_id', path),
        runId: expectRequiredStringField(d, 'run_id', path),
        packageId,
        manifestPath: expectOptionalStringField(d, 'manifest_path', path),
        fileName: expectRequiredStringField(d, 'file_name', path),
        sourcePath: expectRequiredStringField(d, 'source_path', path),
        sourceRevision: expectRequiredStringField(d, 'source_revision', path),
        enabled: expectBooleanField(d, 'enabled', path),
        operatorAuthority: expectBooleanField(d, 'operator_authority', path),
        forbidsBindingSources: expectBooleanField(d, 'forbids_binding_sources', path),
        forbidsBindingRecords: expectBooleanField(d, 'forbids_binding_records', path),
        allowDynamicPorts: expectOptionalBooleanField(d, 'allow_dynamic_ports', isDynamicWebhookPackage(packageId), path),
        availableOutputs: expectStringElements(
          expectRequiredArrayField(d, 'available_outputs', path),
          'available_outputs',
          path,
        ),
        availableActions: expectStringElements(
          expectRequiredArrayField(d, 'available_actions', path),
          'available_actions',
          path,
        ),
        bindings: expectRequiredArrayField(d, 'bindings', path).map((b, bIdx) =>
          decodeBindingInventory(b, `${path} bindings[${bIdx}]`),
        ),
      }
    }),
  }
}

export function decodeKeeperWebhooksPayload(raw: unknown, context = 'GET /api/v1/keepers/:keeper/webhooks'): KeeperWebhooksPayload {
  const rec = expectWireRecord(raw, context)
  return {
    keeper: expectRequiredStringField(rec, 'keeper', context),
    complete: expectBooleanField(rec, 'complete', context),
    connections: expectRequiredArrayField(rec, 'connections', context).map((item, idx) => {
      const path = `${context} connections[${idx}]`
      const c = expectWireRecord(item, path)
      return {
        installationId: expectRequiredStringField(c, 'installation_id', path),
        runId: expectRequiredStringField(c, 'run_id', path),
        fileName: expectRequiredStringField(c, 'file_name', path),
        sourcePath: expectRequiredStringField(c, 'source_path', path),
        sourceRevision: expectRequiredStringField(c, 'source_revision', path),
        enabled: expectBooleanField(c, 'enabled', path),
        operatorAuthority: expectBooleanField(c, 'operator_authority', path),
        bindingId: expectRequiredStringField(c, 'binding_id', path),
        direction: decodeDirection(expectRequiredStringField(c, 'direction', path), path),
        port: expectRequiredStringField(c, 'port', path),
        destination: expectNullableStringField(c, 'destination', path),
        endpointPath: expectNullableStringField(c, 'endpoint_path', path),
        patchbayJack: expectRequiredStringField(c, 'patchbay_jack', path),
        protocol: decodeProtocol(expectRequiredStringField(c, 'protocol', path), path),
        secretName: expectRequiredStringField(c, 'secret_name', path),
        timestampToleranceSeconds: expectNullableIntField(c, 'timestamp_tolerance_seconds', path),
        deliverWhen: decodeCondition(expectRequiredRecordField(c, 'deliver_when', path), path),
        turnContext: decodeTurnContext(c.turn_context, path),
        credentialStatus: decodeCredentialStatus(expectRequiredStringField(c, 'credential_status', path), path),
        canProvision: expectBooleanField(c, 'can_provision', path),
      }
    }),
  }
}

function decodeProvisionReceipt(
  raw: unknown, context: string, request: ProvisionWebhookKeyRequest,
): ProvisionWebhookKeyReceipt {
  const rec = expectWireRecord(raw, context)
  const state = expectRequiredStringField(rec, 'state', context)
  if (state !== 'provisioned') {
    throw new Error(`${context}: 예상치 못한 응답 상태 "${state}"입니다.`)
  }
  const installationId = expectRequiredStringField(rec, 'installation_id', context)
  const bindingId = expectRequiredStringField(rec, 'binding_id', context)
  if (installationId !== request.installationId || bindingId !== request.bindingId || 'error' in rec) {
    throw new Error('키를 등록한 연결이 요청과 일치하지 않습니다.')
  }
  return { state, installationId, bindingId }
}

export function fetchLaneAddonWebhooks(
  installationId?: string,
  signal?: AbortSignal,
): Promise<Result<WebhookInventoryPayload, ApiError>> {
  const query = installationId ? `?installation_id=${encodeURIComponent(installationId)}` : ''
  const path = `${LANE_ADDON_WEBHOOKS_PATH}${query}`
  return apiGet<WebhookInventoryPayload>(path, {
    signal,
    decode: (raw) => decodeWebhookInventoryPayload(raw, `GET ${path}`),
  })
}

export function fetchKeeperWebhooks(
  keeperName: string,
  signal?: AbortSignal,
): Promise<Result<KeeperWebhooksPayload, ApiError>> {
  const path = `/api/v1/keepers/${encodeURIComponent(keeperName)}/webhooks`
  return apiGet<KeeperWebhooksPayload>(path, {
    signal,
    decode: (raw) => decodeKeeperWebhooksPayload(raw, `GET ${path}`),
  })
}

function provisionKey(
  path: string, req: ProvisionWebhookKeyRequest,
): Promise<Result<ProvisionWebhookKeyReceipt, ApiError>> {
  return apiMutate<ProvisionWebhookKeyReceipt>('POST', path, {
    installation_id: req.installationId,
    binding_id: req.bindingId,
    expected_source_revision: req.expectedSourceRevision,
    key: req.key,
    ...(req.createOnly ? { create_only: true } : {}),
  }, {
    decode: (raw) => decodeProvisionReceipt(raw, `POST ${path}`, req),
  })
}

export function provisionInstallationWebhookKey(req: ProvisionWebhookKeyRequest) {
  return provisionKey(INSTALLATION_WEBHOOK_CREDENTIAL_PATH, req)
}

export function decodePokeReceipt(raw: unknown, context = `POST ${WEBHOOK_POKE_PATH}`): PokeWebhookReceipt {
  const rec = expectWireRecord(raw, context)
  const state = expectRequiredStringField(rec, 'state', context)
  if (state !== 'retained' && state !== 'already_retained') {
    throw new Error(`${context}: 예상치 못한 응답 상태 "${state}"입니다.`)
  }
  const eventId = expectRequiredStringField(rec, 'event_id', context)
  if (!eventId.trim()) {
    throw new Error(`${context}: event_id는 비어 있을 수 없습니다.`)
  }
  return { eventId, state, offered: expectBooleanField(rec, 'offered', context) }
}

export function pokeInboundWebhook(
  req: PokeWebhookRequest,
): Promise<Result<PokeWebhookReceipt, ApiError>> {
  const target = {
    installation_id: req.installationId,
    binding_id: req.bindingId,
    expected_source_revision: req.expectedSourceRevision,
  }
  const body = req.payload instanceof PokePayload
    ? `${JSON.stringify(target).slice(0, -1)},"payload":${req.payload.json}}`
    : { ...target, payload: req.payload }
  return apiMutate<PokeWebhookReceipt>('POST', WEBHOOK_POKE_PATH, body, {
    decode: (raw) => decodePokeReceipt(raw, `POST ${WEBHOOK_POKE_PATH}`),
  })
}

function expectNullableString(rec: Record<string, unknown>, field: string, context: string): string | null {
  const value = rec[field]
  if (value === null || value === undefined) return null
  if (typeof value !== 'string') {
    throw new Error(`${context}: "${field}" 필드는 문자열 또는 null 이어야 합니다 (${describeWireType(value)} 수신).`)
  }
  return value
}

function expectNullableNumber(rec: Record<string, unknown>, field: string, context: string): number | null {
  const value = rec[field]
  if (value === null || value === undefined) return null
  if (typeof value !== 'number' || !Number.isFinite(value)) {
    throw new Error(`${context}: "${field}" 필드는 숫자 또는 null 이어야 합니다 (${describeWireType(value)} 수신).`)
  }
  return value
}

function expectTunnelProviderId(raw: string, context: string): WebhookTunnelProviderId {
  if (raw === 'cloudflared' || raw === 'tailscale_funnel') return raw
  throw new Error(`${context}: 지원하지 않는 터널 제공자 "${raw}"입니다.`)
}

export function decodeWebhookTunnelStatus(
  raw: unknown,
  context = `GET ${WEBHOOK_TUNNEL_STATUS_PATH}`,
): WebhookTunnelStatus {
  const rec = expectWireRecord(raw, context)
  const stateRaw = expectRequiredStringField(rec, 'state', context)
  if (stateRaw !== 'stopped' && stateRaw !== 'starting' && stateRaw !== 'running') {
    throw new Error(`${context}: 예상치 못한 터널 상태 "${stateRaw}"입니다.`)
  }
  const providerRaw = expectNullableString(rec, 'provider', context)
  const provider = providerRaw !== null ? expectTunnelProviderId(providerRaw, context) : null
  const effectiveSourceRaw = expectRequiredStringField(rec, 'effective_source', context)
  if (effectiveSourceRaw !== 'tunnel' && effectiveSourceRaw !== 'configured' && effectiveSourceRaw !== 'none') {
    throw new Error(`${context}: 예상치 못한 공개 주소 출처 "${effectiveSourceRaw}"입니다.`)
  }
  const providersRaw = expectRequiredArrayField(rec, 'available_providers', context)
  const availableProviders: WebhookTunnelProviderAvailability[] = providersRaw.map((entry, idx) => {
    const itemCtx = `${context}.available_providers[${idx}]`
    const item = expectWireRecord(entry, itemCtx)
    const installed = item.installed
    if (typeof installed !== 'boolean') {
      throw new Error(`${itemCtx}: "installed" 필드는 불리언이어야 합니다 (${describeWireType(installed)} 수신).`)
    }
    return {
      id: expectTunnelProviderId(expectRequiredStringField(item, 'id', itemCtx), itemCtx),
      label: expectRequiredStringField(item, 'label', itemCtx),
      installed,
      installHint: expectRequiredStringField(item, 'install_hint', itemCtx),
    }
  })
  return {
    state: stateRaw,
    provider,
    publicOrigin: expectNullableString(rec, 'public_origin', context),
    configuredPublicOrigin: expectNullableString(rec, 'configured_public_origin', context),
    effectivePublicOrigin: expectNullableString(rec, 'effective_public_origin', context),
    effectiveSource: effectiveSourceRaw,
    localTarget: expectNullableString(rec, 'local_target', context),
    startedAt: expectNullableNumber(rec, 'started_at', context),
    lastError: expectNullableString(rec, 'last_error', context),
    scope: expectRequiredStringField(rec, 'scope', context),
    availableProviders,
  }
}

export function fetchWebhookTunnelStatus(
  signal?: AbortSignal,
  options?: { readonly timeoutMs?: number },
): Promise<Result<WebhookTunnelStatus, ApiError>> {
  return apiGet<WebhookTunnelStatus>(WEBHOOK_TUNNEL_STATUS_PATH, {
    signal,
    timeoutMs: options?.timeoutMs,
    decode: (raw) => decodeWebhookTunnelStatus(raw, `GET ${WEBHOOK_TUNNEL_STATUS_PATH}`),
  })
}

export function startWebhookTunnel(
  provider?: WebhookTunnelProviderId | null,
): Promise<Result<WebhookTunnelStatus, ApiError>> {
  const body = provider ? { provider } : {}
  return apiMutate<WebhookTunnelStatus>('POST', WEBHOOK_TUNNEL_START_PATH, body, {
    decode: (raw) => decodeWebhookTunnelStatus(raw, `POST ${WEBHOOK_TUNNEL_START_PATH}`),
  })
}

export function stopWebhookTunnel(): Promise<Result<WebhookTunnelStatus, ApiError>> {
  return apiMutate<WebhookTunnelStatus>('POST', WEBHOOK_TUNNEL_STOP_PATH, {}, {
    decode: (raw) => decodeWebhookTunnelStatus(raw, `POST ${WEBHOOK_TUNNEL_STOP_PATH}`),
  })
}

function expectRemoteProvider(raw: string, context: string): RemoteWebhookProvider {
  if (raw === 'github' || raw === 'linear') return raw
  throw new Error(`${context}: 지원하지 않는 원격 제공자 "${raw}"입니다.`)
}

export function decodeRemoteWebhookTargets(
  raw: unknown,
  context = `GET ${WEBHOOK_REMOTE_TARGETS_PATH}`,
): RemoteWebhookTargets {
  const rec = expectWireRecord(raw, context)
  const supported = rec.supported
  if (typeof supported !== 'boolean') {
    throw new Error(`${context}: "supported" 필드는 불리언이어야 합니다 (${describeWireType(supported)} 수신).`)
  }
  const providerRaw = expectNullableString(rec, 'provider', context)
  const provider = providerRaw !== null ? expectRemoteProvider(providerRaw, context) : null
  const reposRaw = expectRequiredArrayField(rec, 'repositories', context)
  const repositories: RemoteWebhookRepoOption[] = reposRaw.map((entry, idx) => {
    const itemCtx = `${context}.repositories[${idx}]`
    const item = expectWireRecord(entry, itemCtx)
    return {
      slug: expectRequiredStringField(item, 'slug', itemCtx),
      name: expectRequiredStringField(item, 'name', itemCtx),
      id: expectRequiredStringField(item, 'id', itemCtx),
    }
  })
  const credsRaw = expectRequiredArrayField(rec, 'credentials', context)
  const credentials: RemoteWebhookCredentialOption[] = credsRaw.map((entry, idx) => {
    const itemCtx = `${context}.credentials[${idx}]`
    const item = expectWireRecord(entry, itemCtx)
    const kind = expectRequiredStringField(item, 'kind', itemCtx)
    if (kind !== 'repositories_token' && kind !== 'keeper') {
      throw new Error(`${itemCtx}: 예상치 못한 인증 종류 "${kind}"입니다.`)
    }
    const label = expectRequiredStringField(item, 'label', itemCtx)
    return kind === 'keeper' ? { kind, keeper: expectRequiredStringField(item, 'keeper', itemCtx), label } : { kind, label }
  })
  const teamsRaw = expectRequiredArrayField(rec, 'teams', context)
  const teams: RemoteLinearTeamOption[] = teamsRaw.map((entry, idx) => {
    const itemCtx = `${context}.teams[${idx}]`
    const item = expectWireRecord(entry, itemCtx)
    return {
      id: expectRequiredStringField(item, 'id', itemCtx),
      key: expectRequiredStringField(item, 'key', itemCtx),
      name: expectRequiredStringField(item, 'name', itemCtx),
    }
  })
  return {
    supported,
    provider,
    protocol: expectRequiredStringField(rec, 'protocol', context),
    publicOrigin: expectNullableString(rec, 'public_origin', context),
    repositories,
    credentials,
    credentialsError: expectNullableString(rec, 'credentials_error', context),
    defaultEvents: expectStringElements(
      expectRequiredArrayField(rec, 'default_events', context),
      'default_events',
      context,
    ),
    availableEvents: expectStringElements(
      expectRequiredArrayField(rec, 'available_events', context),
      'available_events',
      context,
    ),
    teams,
    teamsError: expectNullableString(rec, 'teams_error', context),
  }
}

export function decodeRemoteWebhookRegistrationReceipt(
  raw: unknown,
  context = `POST ${WEBHOOK_REMOTE_REGISTER_PATH}`,
): RemoteWebhookRegistrationReceipt {
  const rec = expectWireRecord(raw, context)
  const active = rec.active
  if (typeof active !== 'boolean') {
    throw new Error(`${context}: "active" 필드는 불리언이어야 합니다 (${describeWireType(active)} 수신).`)
  }
  return {
    provider: expectRemoteProvider(expectRequiredStringField(rec, 'provider', context), context),
    remoteId: expectRequiredStringField(rec, 'remote_id', context),
    targetLabel: expectRequiredStringField(rec, 'target_label', context),
    endpointUrl: expectRequiredStringField(rec, 'endpoint_url', context),
    events: expectStringElements(
      expectRequiredArrayField(rec, 'events', context),
      'events',
      context,
    ),
    active,
    manageUrl: expectNullableString(rec, 'manage_url', context),
  }
}

export function fetchRemoteWebhookTargets(
  protocol: WebhookProtocol,
  options?: { readonly keeper?: string | null; readonly signal?: AbortSignal },
): Promise<Result<RemoteWebhookTargets, ApiError>> {
  const params = new URLSearchParams({ protocol })
  if (options?.keeper && options.keeper.trim() !== '') {
    params.set('keeper', options.keeper.trim())
  }
  const path = `${WEBHOOK_REMOTE_TARGETS_PATH}?${params.toString()}`
  return apiGet<RemoteWebhookTargets>(path, {
    signal: options?.signal,
    decode: (raw) => decodeRemoteWebhookTargets(raw, `GET ${path}`),
  })
}

export function registerRemoteWebhook(
  req: RemoteWebhookRegistrationRequest,
): Promise<Result<RemoteWebhookRegistrationReceipt, ApiError>> {
  const payload =
    req.provider === 'github'
      ? {
          provider: 'github',
          installation_id: req.installationId,
          binding_id: req.bindingId,
          expected_source_revision: req.expectedSourceRevision,
          repo_slug: req.repoSlug,
          credential_kind: req.credential.kind,
          ...(req.credential.kind === 'keeper' ? { credential_keeper: req.credential.keeper } : {}),
          events: [...req.events],
        }
      : {
          provider: 'linear',
          installation_id: req.installationId,
          binding_id: req.bindingId,
          expected_source_revision: req.expectedSourceRevision,
          credential_keeper: req.credentialKeeper,
          all_public_teams: req.allPublicTeams,
          ...(req.allPublicTeams ? {} : { team_id: req.teamId }),
          resource_types: [...req.resourceTypes],
          ...(req.label ? { label: req.label } : {}),
        }
  return apiMutate<RemoteWebhookRegistrationReceipt>('POST', WEBHOOK_REMOTE_REGISTER_PATH, payload, {
    decode: (raw) => decodeRemoteWebhookRegistrationReceipt(raw, `POST ${WEBHOOK_REMOTE_REGISTER_PATH}`),
  })
}

export function provisionKeeperWebhookKey(
  keeperName: string,
  req: ProvisionWebhookKeyRequest,
): Promise<Result<ProvisionWebhookKeyReceipt, ApiError>> {
  const path = `/api/v1/keepers/${encodeURIComponent(keeperName)}/webhook-credentials`
  return provisionKey(path, req)
}

/** Safe path component matching `Lane_webhook_config.component`. */
export function isSafeWebhookComponent(value: string): boolean {
  return value !== '' && value !== '.' && value !== '..' && /^[a-zA-Z0-9._-]+$/.test(value)
}

/** A name that can stand in a webhook's address, as `Lane_webhook_config.is_one_segment` asks. */
export function isWebhookAddressSegment(value: string): boolean {
  return value !== '' && value !== '.' && value !== '..' && !/[/\\\0]/.test(value)
}

/** The path a sender posts to, written as `Lane_webhook_config.endpoint_path` writes it:
 * the public tunnel takes no other spelling. */
export function webhookEndpointPath(installationId: string, bindingId: string): string {
  const segment = (id: string) => encodeURI(id).replace(/[/?#]/g, encodeURIComponent)
  return `/api/v1/lane-webhooks/${segment(installationId)}/${segment(bindingId)}`
}

/** Valid Patchbay jack port segment (disallows `.`, `:`, `/`). */
export function isSafePatchbayPortName(value: string): boolean {
  return value !== '' && /^[a-zA-Z0-9_-]+$/.test(value)
}

/** What the form asks of an outbound destination. `Lane_webhook_config.destination`
 * judges the saved one, and asks more of its host and port. */
export function isValidWebhookDestination(raw: string): boolean {
  try {
    const url = new URL(raw)
    return url.protocol === 'https:'
      && url.hostname !== ''
      && url.username === ''
      && url.password === ''
      && url.hash === ''
  } catch {
    return false
  }
}

const CONTROL_CHARACTERS = /[\x00-\x1f\x7f]/

/**
 * Reads the text of a key field into the key the server stores and checks signatures with
 * (`Webhook_protocol.decode_key`).
 *
 * The server keeps a blank around a key as part of it, and the field does not show it, so a key pasted with one
 * fails every signature. A key that a service issued has none, so it is dropped. A masc_v1 key is the exact text
 * two servers agreed on: the person takes the blank out, on both sides.
 */
export function parseWebhookKey(protocol: WebhookProtocol, typed: string): Result<WebhookKey, string> {
  const key = typed.trim()
  if (protocol === 'masc_v1' && key !== '' && key !== typed) {
    return err('키 앞이나 뒤에 공백이 있습니다. masc_v1은 공백까지 키로 쓰니, 공백을 지운 같은 키를 양쪽에 저장해 주세요.')
  }
  const problem = webhookKeyProblem(protocol, key)
  return problem === null ? ok(key as WebhookKey) : err(problem)
}

function webhookKeyProblem(protocol: WebhookProtocol, key: string): string | null {
  if (protocol === 'bearer_v1' || protocol === 'cloudevents_v1') {
    if (key === '') return '공유 토큰을 입력해 주세요.'
    if (!/^[\x21-\x7e]+$/.test(key)) {
      return `${protocol} 토큰은 공백·줄바꿈·제어문자가 없는 출력 가능한 ASCII 문자열이어야 합니다.`
    }
    return null
  }
  if (protocol !== 'standard_v1') {
    if (key === '') return '서명 키 또는 토큰을 입력해 주세요.'
    return CONTROL_CHARACTERS.test(key) ? '서명 키에 줄바꿈이나 제어문자가 들어 있습니다. 지우고 다시 입력해 주세요.' : null
  }
  const parts = key.split('_')
  const encoded = parts[1]
  if (parts.length !== 2 || parts[0] !== 'whsec' || encoded === undefined || encoded === '') {
    return 'standard_v1 키는 whsec_<base64> 형식이어야 합니다.'
  }
  try {
    const decoded = atob(encoded)
    if (decoded.length < STANDARD_KEY_MIN_BYTES || decoded.length > STANDARD_KEY_MAX_BYTES) {
      return `standard_v1 키는 디코딩 후 ${STANDARD_KEY_MIN_BYTES}~${STANDARD_KEY_MAX_BYTES}바이트(192~512비트)여야 합니다.`
    }
    if (btoa(decoded) !== encoded) {
      return 'standard_v1 키의 Base64 인코딩이 표준 형식이 아닙니다.'
    }
  } catch {
    return 'standard_v1 키의 Base64 부분이 올바르지 않습니다.'
  }
  return null
}

/** Generate a cryptographically random signing key matching the selected protocol. */
export function generateWebhookKey(protocol: WebhookProtocol): string {
  const bytes = new Uint8Array(WEBHOOK_KEY_BYTES)
  globalThis.crypto.getRandomValues(bytes)
  if (protocol === 'standard_v1') {
    let binary = ''
    for (const byte of bytes) binary += String.fromCharCode(byte)
    return `whsec_${btoa(binary)}`
  }
  const hex = Array.from(bytes, (b) => b.toString(16).padStart(2, '0')).join('')
  if (protocol === 'stripe_v1') return `whsec_${hex}`
  return hex
}

export interface WebhookDraft {
  readonly id: string
  readonly direction: 'inbound' | 'outbound'
  readonly port: string
  readonly destination: string
  readonly identityKind: 'installation' | 'keeper'
  readonly keeperName: string
  readonly protocol: WebhookProtocol
  readonly secretName: string
  readonly timestampToleranceSeconds: string
  /** One JSON Pointer on each line. Read only for an inbound protocol that takes a key. */
  readonly eventKey: string
  /** Omitted by forms that leave this setting alone. An empty list removes all conditions. */
  readonly conditions?: readonly ConditionDraft[]
  readonly turnContext?: ContextDraft
}

/**
 * Validate a Webhook add/edit form draft against `Lane_webhook_config` rules.
 *
 * Saving replaces the whole entry. Check the edited event key and delivery conditions together.
 */
export function validateWebhookDraft(
  draft: WebhookDraft,
  existingBindings: readonly WebhookBindingInventory[],
  editingId: string | null,
): Result<{ readonly webhookId: string; readonly spec: WebhookSpec }, string> {
  const checked = checkWebhookDraft(draft, existingBindings, editingId)
  if (!checked.ok) return checked
  const held = existingBindings.find((b) => b.id === editingId)
  const { spec, webhookId } = checked.value
  if (held?.fork && (webhookId !== held.id || spec.direction !== 'inbound' ||
      spec.outputId !== held.port || spec.identity.kind !== 'installation' || spec.protocol !== 'masc_v1')) {
    return err('패널 초대 회선의 대상이나 수신 방식을 바꾸려면 방송국의 연결 설정에서 변경하세요.')
  }
  if (spec.direction !== 'inbound') return checked
  const delivery = draft.conditions === undefined
    ? ok(held?.deliverWhen ?? {})
    : readConditionRows(draft.conditions)
  if (!delivery.ok) return delivery
  const deliverWhen = delivery.value
  const eventKey = draftEventKey(draft, deliverWhen)
  if (!eventKey.ok) return eventKey
  const selected = readTurnContext(draft.turnContext ?? contextDraft(held?.turnContext),
    draft.protocol, draft.identityKind, deliverWhen)
  if (!selected.ok) return selected
  return ok({
    webhookId: checked.value.webhookId,
    spec: {
      ...spec,
      ...(held?.fork ? { fork: held.fork } : {}),
      ...(Object.keys(deliverWhen).length > 0 ? { deliverWhen } : {}),
      ...(eventKey.value.length > 0 ? { eventKey: eventKey.value } : {}),
      ...(selected.value !== null ? { turnContext: selected.value } : {}),
    },
  })
}

function checkWebhookDraft(
  draft: WebhookDraft,
  existingBindings: readonly WebhookBindingInventory[],
  editingId: string | null,
): Result<{ readonly webhookId: string; readonly spec: WebhookSpec }, string> {
  const webhookId = draft.id.trim()
  if (!isSafeWebhookComponent(webhookId)) {
    return err('연결 ID는 영문·숫자·._- 만 사용할 수 있으며 비어 있거나 . / .. 일 수 없습니다.')
  }
  if (editingId === null && existingBindings.some((b) => b.id === webhookId)) {
    return err(`이미 "${webhookId}" 이름의 Webhook 연결이 있습니다.`)
  }
  const secretName = draft.secretName.trim()
  if (!isSafeWebhookComponent(secretName)) {
    return err('시크릿 이름은 영문·숫자·._- 만 사용할 수 있습니다.')
  }
  const port = draft.port.trim()
  if (!isSafePatchbayPortName(port)) {
    return err(
      draft.direction === 'inbound'
        ? '수신 출력 포트(output_id)는 영문·숫자·_- 만 사용할 수 있습니다 (점 `.` 제외).'
        : '발신 동작 포트(action_id)는 영문·숫자·_- 만 사용할 수 있습니다 (점 `.` 제외).',
    )
  }
  if (draft.direction === 'inbound' && port === 'all') {
    return err('수신 출력 포트 이름 "all"은 Patchbay 전체 와일드카드 예약어라 사용할 수 없습니다.')
  }
  let identity: WebhookIdentity
  if (draft.identityKind === 'installation') {
    identity = { kind: 'installation' }
  } else {
    const keeper = draft.keeperName.trim()
    if (!isSafeWebhookComponent(keeper)) {
      return err('대상 Keeper 이름을 입력해 주세요 (영문·숫자·._-).')
    }
    identity = { kind: 'keeper', keeper }
  }

  // Enforce Lane_webhook_config.keeper_owner: one installation must use one identity.
  const siblings = existingBindings.filter((b) => b.id !== editingId)
  if (siblings.length > 0) {
    const first = siblings[0]!.identity
    const mismatch = first.kind !== identity.kind
      || (first.kind === 'keeper' && identity.kind === 'keeper' && first.keeper !== identity.keeper)
    if (mismatch) {
      const ownerLabel = first.kind === 'installation' ? '설치 공용(installation)' : `Keeper @${first.keeper}`
      return err(`이 선언의 다른 연결이 이미 ${ownerLabel} 주체를 사용 중입니다. 다른 소유 주체는 새 Webhook 선언 파일을 만들어 분리하세요.`)
    }
  }

  const info = WEBHOOK_PROTOCOL_INFO[draft.protocol]
  if (draft.direction === 'inbound') {
    if (!info.inboundSupported) {
      return err(`${draft.protocol} 프로토콜은 발신(outbound) 전용입니다.`)
    }
    if (info.toleranceMode === 'required') {
      const rawTol = draft.timestampToleranceSeconds.trim()
      if (!/^\d+$/.test(rawTol)) {
        return err(`${draft.protocol} 수신 연결은 양의 정수 타임스탬프 허용 오차(초)가 필요합니다.`)
      }
      const seconds = Number(rawTol)
      if (!Number.isSafeInteger(seconds) || seconds <= 0) {
        return err('타임스탬프 허용 오차는 1초 이상의 정수여야 합니다.')
      }
      return ok({
        webhookId,
        spec: {
          direction: 'inbound',
          outputId: port,
          identity,
          protocol: draft.protocol,
          secretName,
          timestampToleranceSeconds: seconds,
        },
      })
    }
    if (info.toleranceMode === 'optional') {
      const rawTol = draft.timestampToleranceSeconds.trim()
      if (rawTol !== '') {
        if (!/^\d+$/.test(rawTol) || Number(rawTol) <= 0 || !Number.isSafeInteger(Number(rawTol))) {
          return err('타임스탬프 허용 오차는 비워 두거나 1초 이상의 정수로 입력하세요.')
        }
        return ok({
          webhookId,
          spec: {
            direction: 'inbound',
            outputId: port,
            identity,
            protocol: draft.protocol,
            secretName,
            timestampToleranceSeconds: Number(rawTol),
          },
        })
      }
    }
    return ok({
      webhookId,
      spec: {
        direction: 'inbound',
        outputId: port,
        identity,
        protocol: draft.protocol,
        secretName,
      },
    })
  }

  if (!info.outboundSupported) return err(`${info.shortLabel} 연결은 수신 전용입니다.`)
  if (siblings.some((b) => b.direction === 'outbound' && b.port === port)) {
    return err(`발신 동작 포트 "${port}"은(는) 이미 다른 발신 연결이 사용 중입니다.`)
  }
  const destination = draft.destination.trim()
  if (!isValidWebhookDestination(destination)) {
    return err('발신 대상 URL은 인증정보(user:pass@)나 프래그먼트(#)가 없는 HTTPS 주소여야 합니다.')
  }
  return ok({
    webhookId,
    spec: {
      direction: 'outbound',
      actionId: port,
      destination,
      identity,
      protocol: draft.protocol,
      secretName,
    },
  })
}

export function fullEndpointUrl(endpointPath: string): string {
  if (typeof window !== 'undefined' && window.location?.origin && window.location.origin !== 'null') {
    return `${window.location.origin}${endpointPath}`
  }
  return endpointPath
}

export function isLocalhostUrl(url: string): boolean {
  try {
    const parsed = new URL(url)
    return parsed.hostname === 'localhost' || parsed.hostname === '127.0.0.1' || parsed.hostname === '::1' || parsed.hostname === '[::1]'
  } catch {
    return false
  }
}

export function protocolShortLabel(protocol: WebhookProtocol): string {
  return WEBHOOK_PROTOCOL_INFO[protocol].shortLabel
}

export function protocolSignatureGuide(protocol: WebhookProtocol, toleranceSeconds: number | null, direction: 'inbound' | 'outbound' = 'inbound'): string {
  const info = webhookGuide(protocol, direction)
  const tol = toleranceSeconds !== null ? ` · 허용 오차 ${toleranceSeconds}초` : ''
  return `${info.headerSpec}${tol}`
}

/** Build a ready-to-run shell curl snippet to test an inbound webhook binding locally. */
export function buildWebhookCurlExample(
  protocol: WebhookProtocol,
  url: string,
  toleranceSeconds?: number | null,
  secretOverride?: string,
): string {
  const safeUrl = shellQuote(url)
  const cleanSecret = sanitizeShellArg(secretOverride ?? '')
  const quotedSecret = (placeholder: string) =>
    cleanSecret !== '' ? shellQuote(cleanSecret) : `"${placeholder}"`
  switch (protocol) {
    case 'github_v1':
      return [
        `SECRET=${quotedSecret('<저장한-키>')}`,
        'BODY=\'{"action":"opened","pull_request":{"number":42,"title":"test"}}\'',
        'SIG="sha256=$(printf \'%s\' "$BODY" | openssl dgst -sha256 -hmac "$SECRET" -r | awk \'{print $1}\')"',
        `curl -sS -X POST ${safeUrl} \\`,
        '  -H "Content-Type: application/json" \\',
        '  -H "X-GitHub-Delivery: gh-test-001" \\',
        '  -H "X-Hub-Signature-256: $SIG" \\',
        '  --data-binary "$BODY"',
      ].join('\n')
    case 'stripe_v1':
      return [
        `SECRET=${quotedSecret('<저장한-whsec-키>')}`,
        'TS=$(date +%s)',
        'BODY=\'{"id":"evt_test_001","type":"checkout.session.completed"}\'',
        'V1=$(printf \'%s.%s\' "$TS" "$BODY" | openssl dgst -sha256 -hmac "$SECRET" -r | awk \'{print $1}\')',
        `curl -sS -X POST ${safeUrl} \\`,
        '  -H "Content-Type: application/json" \\',
        '  -H "Stripe-Signature: t=$TS,v1=$V1" \\',
        '  --data-binary "$BODY"',
      ].join('\n')
    case 'slack_v1':
      return [
        `SECRET=${quotedSecret('<Slack-Signing-Secret>')}`,
        'TS=$(date +%s)',
        'BODY=\'{"event_id":"Ev001","type":"event_callback","event":{"type":"app_mention","text":"hello"}}\'',
        'SIG="v0=$(printf \'v0:%s:%s\' "$TS" "$BODY" | openssl dgst -sha256 -hmac "$SECRET" -r | awk \'{print $1}\')"',
        `curl -sS -X POST ${safeUrl} \\`,
        '  -H "Content-Type: application/json" \\',
        '  -H "X-Slack-Request-Timestamp: $TS" \\',
        '  -H "X-Slack-Signature: $SIG" \\',
        '  --data-binary "$BODY"',
      ].join('\n')
    case 'linear_v1':
      return [
        `SECRET=${quotedSecret('<Linear-Signing-Secret>')}`,
        ...(toleranceSeconds !== null && toleranceSeconds !== undefined
          ? [
              'TS_MS=$(($(date +%s) * 1000))',
              'BODY="{\\"action\\":\\"create\\",\\"type\\":\\"Issue\\",\\"webhookTimestamp\\":$TS_MS,\\"data\\":{\\"title\\":\\"Fix bug\\"}}"',
            ]
          : ['BODY=\'{"action":"create","type":"Issue","data":{"title":"Fix bug"}}\'']),
        'SIG=$(printf \'%s\' "$BODY" | openssl dgst -sha256 -hmac "$SECRET" -r | awk \'{print $1}\')',
        `curl -sS -X POST ${safeUrl} \\`,
        '  -H "Content-Type: application/json" \\',
        '  -H "Linear-Delivery: lin-test-001" \\',
        '  -H "Linear-Signature: $SIG" \\',
        '  --data-binary "$BODY"',
      ].join('\n')
    case 'standard_v1': {
      const b64 = cleanSecret.startsWith('whsec_') && cleanSecret.length > 'whsec_'.length
        ? shellQuote(cleanSecret.slice('whsec_'.length))
        : '"<whsec_뒤-base64>" # 예: whsec_XXXX에서 XXXX 부분'
      return [
        `SECRET_B64=${b64}`,
        'ID="msg_test_001"; TS=$(date +%s)',
        'BODY=\'{"event":"demo.ping","ok":true}\'',
        'KEY_HEX=$(printf \'%s\' "$SECRET_B64" | base64 -d | xxd -p -c 256)',
        'SIG=$(printf \'%s.%s.%s\' "$ID" "$TS" "$BODY" | openssl dgst -sha256 -mac HMAC -macopt "hexkey:$KEY_HEX" -binary | base64)',
        `curl -sS -X POST ${safeUrl} \\`,
        '  -H "Content-Type: application/json" \\',
        '  -H "webhook-id: $ID" \\',
        '  -H "webhook-timestamp: $TS" \\',
        '  -H "webhook-signature: v1,$SIG" \\',
        '  --data-binary "$BODY"',
      ].join('\n')
    }
    case 'cloudevents_v1':
    case 'cloudevents_hmac_v1': {
      const signed = protocol === 'cloudevents_hmac_v1'
      return [
        `SECRET=${quotedSecret(signed ? '<저장한-키>' : '<저장한-토큰>')}`,
        '# 새 이벤트를 보내려면 id를 바꾸세요.',
        'BODY=\'{"specversion":"1.0","source":"urn:masc:demo","id":"evt-001","type":"demo.ping","data":{"ok":true}}\'',
        ...(signed ? ['SIG="sha256=$(printf \'%s\' "$BODY" | openssl dgst -sha256 -hmac "$SECRET" -r | awk \'{print $1}\')"'] : []),
        `curl -sS -X POST ${safeUrl} \\`,
        '  -H "Content-Type: application/cloudevents+json" \\',
        signed ? '  -H "X-Signature-256: $SIG" \\' : '  -H "Authorization: Bearer $SECRET" \\',
        '  --data-binary "$BODY"',
      ].join('\n')
    }
    case 'vercel_v1':
      return [
        `SECRET=${quotedSecret('<Vercel-Webhook-Secret>')}`,
        'BODY=\'{"id":"evt-demo","type":"deployment.succeeded","payload":{"name":"demo"}}\'',
        'SIG=$(printf \'%s\' "$BODY" | openssl dgst -sha1 -hmac "$SECRET" -r | awk \'{print $1}\')',
        `curl -sS -X POST ${safeUrl} \\`,
        '  -H "Content-Type: application/json" \\',
        '  -H "X-Vercel-Signature: $SIG" \\',
        '  --data-binary "$BODY"',
      ].join('\n')
    case 'hmac_sha256_v1':
      return [
        `SECRET=${quotedSecret('<저장한-키>')}`,
        'BODY=\'{"id":"evt-001","event":"order.paid"}\'',
        'SIG="sha256=$(printf \'%s\' "$BODY" | openssl dgst -sha256 -hmac "$SECRET" -r | awk \'{print $1}\')"',
        `curl -sS -X POST ${safeUrl} \\`,
        '  -H "Content-Type: application/json" \\',
        '  -H "X-Delivery-Id: hmac-test-001" \\',
        '  -H "X-Signature-256: $SIG" \\',
        '  --data-binary "$BODY"',
      ].join('\n')
    case 'bearer_v1':
      return [
        `TOKEN=${quotedSecret('<저장한-토큰>')}`,
        'BODY=\'{"id":"evt-001","event":"pipeline.done"}\'',
        `curl -sS -X POST ${safeUrl} \\`,
        '  -H "Content-Type: application/json" \\',
        '  -H "Authorization: Bearer $TOKEN" \\',
        '  -H "Idempotency-Key: bearer-test-001" \\',
        '  --data-binary "$BODY"',
      ].join('\n')
    case 'masc_v1':
      return [
        `SECRET=${quotedSecret('<저장한-키>')}`,
        'BODY=\'{"delivery_id":"masc-test-001","payload":{"hello":"world"}}\'',
        'SIG="sha256=$(printf \'%s\' "$BODY" | openssl dgst -sha256 -hmac "$SECRET" -r | awk \'{print $1}\')"',
        `curl -sS -X POST ${safeUrl} \\`,
        '  -H "Content-Type: application/json" \\',
        '  -H "X-MASC-Signature: $SIG" \\',
        '  --data-binary "$BODY"',
      ].join('\n')
    case 'discord_v1':
      return '# discord_v1은 발신(outbound) 전용입니다.'
  }
}

/** The jack a webhook binding sounds on: an inbound one sends from its Add-on, an outbound one is an action the
 *  Add-on takes. */
export function webhookJack(
  direction: 'inbound' | 'outbound',
  runId: string,
  installationId: string,
  port: string,
): string {
  const addon = moduleAddrKey({ kind: 'addon', runId, installationId })
  return direction === 'inbound' ? outJack(addon, port) : inJack(addon, `act:${port}`)
}
