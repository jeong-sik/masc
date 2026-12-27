/** What the trigger wizard can connect: webhook protocols, sender recipes and device signals. */

import type { WebhookProtocol } from './addon-inputs'
import {
  SIGNAL_TRIGGER_CATEGORIES,
  SIGNAL_TRIGGER_TRANSPORTS,
  WEBHOOK_PROTOCOL_INFO,
  WEBHOOK_PROTOCOLS,
  webhookDefaults,
  type SignalTriggerCategory,
  type SignalTriggerKind,
} from './addon-webhooks'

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
  ...SIGNAL_TRIGGER_CATEGORIES.map((cat) => ({ id: cat, label: cat })),
]

/** The senders whose code step 3 writes, ready to paste. */
export type SenderRecipe = 'apps_script' | 'google_forms' | 'google_calendar'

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
  readonly example?: SenderRecipe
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
      'Google 계정마다 script.google.com에서 새 프로젝트를 만들고 아래 코드를 붙여 넣습니다. 계정 여러 개가 같은 코드와 토큰을 써도 account로 구분됩니다.',
      'installTriggers를 한 번 실행하고 권한을 허용합니다. 그 뒤로 캘린더가 바뀌거나 새 메일이 오면 이 주소로 보냅니다.',
      'Apps Script와 iPhone은 이 컴퓨터 밖에서 보냅니다. 위 수신 주소가 localhost면 터널을 먼저 켜세요.',
      'iPhone 단축어는 URL의 콘텐츠 가져오기에서 방법 POST, 헤더 Authorization: Bearer <토큰>, 요청 본문 JSON으로 같은 주소를 부릅니다.',
      '단축어 본문은 매번 같아도 됩니다. id가 없는 요청은 보낼 때마다 새 이벤트로 받습니다.',
    ],
    example: 'apps_script',
  },
  {
    id: 'wh-google-calendar',
    source: 'webhook',
    category: 'http_webhook',
    popular: true,
    label: 'Google Calendar 일정별 변경',
    shortLabel: 'Google Calendar',
    summary: '기본 캘린더에서 바뀐 일정의 ID, 상태, 시각과 링크를 보냅니다. 제목, 설명, 참석자와 메일은 읽지 않습니다.',
    keywords: ['google calendar', '구글', '캘린더', '일정', '취소', '변경', 'apps script'],
    defaultDirection: 'inbound',
    bidirectional: false,
    defaultProtocol: 'bearer_v1',
    defaultBindingId: 'google-calendar',
    defaultPort: 'calendar_event',
    setupSteps: [
      '외부에서 열리는 HTTPS 수신 주소와 Bearer 토큰을 사용합니다. 이벤트 키는 비워 두세요.',
      'script.google.com에서 본인만 쓰는 새 프로젝트를 만듭니다. 프로젝트 설정에서 appsscript.json 표시를 켭니다.',
      '편집기에서 appsscript.json과 Code.gs에 각각 붙여 넣습니다. 별도 Cloud 프로젝트를 연결했다면 Calendar API도 켜세요.',
      '프로젝트 설정의 스크립트 속성에 MASC_WEBHOOK_TOKEN을 추가하고 위 토큰을 값으로 넣습니다.',
      'installCalendarEvents를 한 번 실행하고 권한을 허용합니다. 첫 조회는 기존 일정을 보내지 않습니다.',
      '5분마다 계정 이메일과 변경된 일정 정보를 MASC로 보냅니다. 연결한 Keeper와 그 모델도 볼 수 있습니다.',
      'calendar_sync_reset은 변경 기록이 끊겼다는 알림입니다. 그동안 바뀐 일정은 캘린더에서 직접 확인하세요.',
    ],
    example: 'google_calendar',
  },
  {
    id: 'wh-google-forms',
    source: 'webhook',
    category: 'http_webhook',
    popular: true,
    label: 'Google Forms 신청서',
    shortLabel: 'Google Forms',
    summary: '누구나 쓸 수 있는 신청서에 답이 들어올 때마다 Keeper에게 전합니다. 어떤 질문의 답을 보낼지는 직접 고릅니다.',
    keywords: ['google forms', 'google', '구글', '구글 폼', '폼', '설문', '신청', '접수', '응답'],
    defaultDirection: 'inbound',
    bidirectional: false,
    defaultProtocol: 'bearer_v1',
    defaultBindingId: 'google-forms',
    defaultPort: 'form_answered',
    setupSteps: [
      'Google Forms 의 폼 편집 화면에서 더보기(⋮) → Apps Script 를 열고 아래 코드를 붙여 넣습니다.',
      '보낼 질문의 제목을 SEND_QUESTIONS 에 그대로 적습니다. 여기 적은 질문의 답만 Keeper 와 Keeper 가 쓰는 모델에 전해집니다.',
      'installTriggers 를 한 번 실행하고 권한을 허용합니다. 그 뒤로 답이 들어올 때마다 이 주소로 보냅니다.',
      'masc 에 닿지 못한 답은 다시 보내지 않고 설문에만 남습니다. Apps Script 의 실행 기록에 실패로 보입니다.',
      'Google 은 이 컴퓨터 밖에서 보냅니다. 위 수신 주소가 localhost 면 터널을 먼저 켜세요.',
      '폼 링크를 아는 사람은 누구나 답을 보낼 수 있고, 답 하나마다 Keeper 가 깨어납니다.',
    ],
    example: 'google_forms',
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
    '아래 브리지 명령을 터미널에 붙여 넣어 UDP 리스너를 시작합니다.',
    '`signal-send udp` 또는 IoT 기기·Wake-on-LAN 패킷으로 신호 수신을 확인하세요.',
  ],
  port_knock: [
    '아래 브리지 명령을 터미널에서 실행하면 지정한 포트 시퀀스 노킹을 감시합니다.',
    '지정한 순서가 감지되면 브리지가 Patchbay에 신호를 보냅니다.',
  ],
  tcp: [
    '아래 브리지 명령을 실행하면 지정한 포트에서 줄바꿈 구분 TCP 메시지를 기다립니다.',
    '`signal-send tcp` 또는 `nc`로 JSON·텍스트 한 줄을 보내 수신을 확인하세요.',
  ],
  unix: [
    '아래 브리지 명령을 실행하면 소유자 전용(0600) Unix 도메인 소켓 파일이 생성됩니다.',
    'git hook · Hammerspoon · 셸 스크립트에서 `signal-send unix`로 로컬 이벤트를 즉시 전달하세요.',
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
    '패드·건반 입력이나 `signal-send midi` 테스트 명령으로 수신을 확인하세요.',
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
    '아래 브리지 명령을 실행하면 지정한 크론 예약 또는 초 간격마다 규칙적으로 신호를 보냅니다.',
    '정기 브리핑이나 점검을 담당하는 Keeper에 케이블을 연결하세요.',
  ],
  git_watch: [
    '기본값 .은 명령을 실행한 폴더의 저장소를 감시합니다. 다른 저장소는 절대 경로를 입력하세요.',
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

function inCategory(category: WizardCategory): readonly WizardTriggerChoice[] {
  switch (category) {
    case 'all': return WIZARD_TRIGGER_CHOICES
    case 'popular': return WIZARD_TRIGGER_CHOICES.filter((c) => c.popular)
    default: return WIZARD_TRIGGER_CHOICES.filter((c) => c.category === category)
  }
}

export function filterWizardTriggers(
  query: string,
  category: WizardCategory,
): readonly WizardTriggerChoice[] {
  const tokens = query
    .trim()
    .toLowerCase()
    .split(/\s+/)
    .filter(Boolean)
  // A search from the opening tab looks at every trigger.
  const pool = inCategory(tokens.length > 0 && category === 'popular' ? 'all' : category)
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

export function countWizardTriggers(category: WizardCategory): number {
  return inCategory(category).length
}
