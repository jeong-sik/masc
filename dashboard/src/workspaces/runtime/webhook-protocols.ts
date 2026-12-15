// The editor, Patchbay wizard, quick presets and Keeper inventory use
// these same directions, public labels and suggested ports.
export type ToleranceMode = 'required' | 'optional' | 'forbidden'

type Direction = 'inbound' | 'outbound'
type KeyMode = 'shared' | 'issued' | 'mixed' | 'approval'

export const DEFAULT_STANDARD_TOLERANCE_SECONDS = 300

export interface WebhookProtocolInfo {
  readonly id: string
  readonly label: string
  readonly shortLabel: string
  readonly summary: string
  readonly defaultDirection: 'inbound' | 'outbound'
  readonly inboundId: string
  readonly popular: boolean
  readonly keywords: readonly string[]
  readonly setupSteps: readonly string[]
  readonly keyMode: KeyMode
  readonly outboundSpec?: string
  readonly urlToken: boolean
  readonly providers: readonly string[]
  readonly inboundSupported: boolean
  readonly outboundSupported: boolean
  readonly toleranceMode: ToleranceMode
  readonly headerSpec: string
  readonly keyPlaceholder: string
  readonly keyHint: string
  readonly destinationPlaceholder: string
  readonly suggestedInboundPort: string
  readonly suggestedOutboundPort: string
}

const cloudEvent = {
  providers: ['CloudEvents 1.0'], defaultDirection: 'inbound', keyMode: 'shared', popular: false,
  inboundSupported: true, outboundSupported: false, urlToken: false, toleranceMode: 'forbidden',
  destinationPlaceholder: '', suggestedOutboundPort: '',
} as const

const cloudSteps = [
  '수신 주소에 이벤트 하나를 POST하세요. JSON 본문에는 specversion, source, id, type을 넣고 Content-Type을 application/cloudevents+json으로 지정하세요.',
  '발생 시각을 보려면 time을 넣으세요. 같은 source와 id로 다시 보낼 때는 원래 요청을 유지하세요.',
] as const

const catalog = {
  github_v1: {
    id: 'wh-github',
    label: 'GitHub · Gitea · Forgejo',
    summary: 'PR, 댓글, 푸시, 이슈, CI 이벤트를 패치에 연결합니다.',
    popular: true,
    keywords: ['github', 'gitea', 'forgejo', 'pr', 'push', 'issue', 'webhook', '깃헙'],
    defaultDirection: 'inbound',
    inboundId: 'github-events',
    keyMode: 'shared',
    urlToken: false,
    shortLabel: 'GitHub',
    providers: ['GitHub', 'Gitea', 'Forgejo'],
    inboundSupported: true,
    outboundSupported: true,
    toleranceMode: 'forbidden',
    outboundSpec: 'X-Hub-Signature-256 · X-GitHub-Delivery · X-GitHub-Event masc.patchbay',
    headerSpec: 'X-Hub-Signature-256: sha256=<hex> · X-GitHub-Delivery',
    keyPlaceholder: 'GitHub Webhook Secret 입력 또는 랜덤 생성',
    keyHint: 'GitHub 저장소 Settings → Webhooks 의 Secret 값과 동일한 문자열을 저장하세요.',
    destinationPlaceholder: 'https://receiver.example/github-webhook',
    suggestedInboundPort: 'github_event',
    suggestedOutboundPort: 'notify_github',
    setupSteps: [
      'GitHub 저장소 → Settings → Webhooks → Add webhook 을 엽니다.',
      'Payload URL 에 아래 수신 주소를, Content type 은 application/json 을 선택합니다.',
      'Secret 에 저장한 서명 키를 그대로 붙여 넣고 Add webhook 을 누릅니다.',
    ],
  },
  slack_v1: {
    id: 'wh-slack',
    label: 'Slack 채널 알림 · 이벤트 · 명령 · 버튼',
    summary: '채널로 알림을 보내거나 멘션, 슬래시 명령, 버튼 클릭을 받아 Keeper를 실행합니다.',
    popular: true,
    keywords: ['slack', '슬랙', '알림', '멘션', 'incoming webhook', 'events api', 'slash', 'command', 'button', 'block_actions', '슬래시', '명령', '버튼', '상호작용'],
    defaultDirection: 'outbound',
    inboundId: 'slack-events',
    keyMode: 'issued',
    urlToken: true,
    shortLabel: 'Slack',
    providers: ['Slack Events API', 'Slack Incoming Webhook'],
    inboundSupported: true,
    outboundSupported: true,
    toleranceMode: 'required',
    outboundSpec: 'Slack Incoming Webhook · JSON',
    headerSpec: 'X-Slack-Request-Timestamp + X-Slack-Signature: v0=<hex> (url_verification 자동 응답)',
    keyPlaceholder: 'Slack Signing Secret',
    keyHint: 'Slack 앱의 Basic Information에서 Signing Secret을 복사해 저장하세요.',
    destinationPlaceholder: 'https://hooks.slack.com/services/T000/B000/XXXX',
    suggestedInboundPort: 'slack_event',
    suggestedOutboundPort: 'notify_slack',
    setupSteps: [
      'Slack 앱의 Signing Secret을 키로 저장하고 아래 수신 주소를 복사하세요.',
      '멘션과 메시지는 Event Subscriptions의 Request URL에 등록하세요. 주소 확인에 자동 응답합니다.',
      '명령은 Slash Commands에서 원하는 명령의 Request URL을, 버튼은 Interactivity & Shortcuts의 Request URL을 설정하세요.',
      '명령과 버튼은 수신을 확인하면 빈 응답을 보냅니다. 채널에 답하려면 별도 발신 연결을 사용하세요.',
    ],
  },
  discord_v1: {
    id: 'wh-discord',
    label: 'Discord 채널 알림 발신',
    summary: 'Keeper 턴 완료·작업 제출 이벤트를 Discord 채널 Embed 메시지로 자동 전송합니다.',
    popular: true,
    keywords: ['discord', '디스코드', '알림', 'embed', '채널'],
    defaultDirection: 'outbound',
    inboundId: '',
    keyMode: 'approval',
    urlToken: true,
    shortLabel: 'Discord',
    providers: ['Discord Webhook'],
    inboundSupported: false,
    outboundSupported: true,
    toleranceMode: 'forbidden',
    headerSpec: 'Discord Embed JSON (content + embeds) · 발신 전용',
    keyPlaceholder: '승인 증빙 키 (랜덤 키 생성 클릭)',
    keyHint: 'Discord Webhook URL 자체에 토큰이 포함됩니다. 랜덤 키를 생성해 저장하면 MASC 호스트 발신 승인이 완료됩니다.',
    destinationPlaceholder: 'https://discord.com/api/webhooks/123456789/token',
    suggestedInboundPort: '',
    suggestedOutboundPort: 'alert_discord',
    setupSteps: [
      'Discord 채널 설정 → 연동(Integrations) → 웹후크(Webhooks) → 새 웹후크 만들기 후 URL을 복사합니다.',
      '복사한 https://discord.com/api/webhooks/... 주소를 입력하고 연결하면 자동 발신됩니다.',
    ],
  },
  bearer_v1: {
    id: 'wh-bearer',
    label: 'GitLab · n8n · Grafana · 공유 토큰',
    summary: 'Bearer, X-Gitlab-Token, X-Api-Key를 사용하는 자동화·모니터링 도구의 이벤트를 받습니다.',
    popular: true,
    keywords: ['gitlab', 'n8n', 'zapier', 'make', 'grafana', 'alertmanager', 'bearer', 'token', '토큰'],
    defaultDirection: 'inbound',
    inboundId: 'token-hook',
    keyMode: 'shared',
    urlToken: false,
    shortLabel: 'Bearer/Token',
    providers: ['GitLab', 'Grafana', 'Alertmanager', 'n8n', '사용자 지정 인증 헤더'],
    inboundSupported: true,
    outboundSupported: true,
    toleranceMode: 'forbidden',
    outboundSpec: 'Authorization Bearer · X-Webhook-Token',
    headerSpec: 'Authorization: Bearer <token> / X-Webhook-Token / X-Gitlab-Token / X-Api-Key',
    keyPlaceholder: '공유 토큰 문자열 입력 또는 랜덤 생성',
    keyHint: 'GitLab X-Gitlab-Token 또는 Authorization: Bearer 헤더로 전송하는 서비스와 바로 연결됩니다.',
    destinationPlaceholder: 'https://hooks.zapier.com/hooks/catch/...',
    suggestedInboundPort: 'token_event',
    suggestedOutboundPort: 'trigger_webhook',
    setupSteps: [
      '수신 주소와 인증 헤더를 지정할 수 있는 서비스에서 사용하세요.',
      '인증 헤더로 Authorization: Bearer <저장한 토큰> 또는 X-Gitlab-Token: <저장한 토큰> 을 설정합니다.',
    ],
  },
  stripe_v1: {
    id: 'wh-stripe',
    label: 'Stripe 결제 · 구독 웹훅',
    summary: 'Stripe 결제 성공·환불·구독 변경 이벤트를 Stripe-Signature 검증과 함께 수신합니다.',
    popular: false,
    keywords: ['stripe', '결제', '구독', '스트라이프', 'whsec'],
    defaultDirection: 'inbound',
    inboundId: 'stripe-events',
    keyMode: 'issued',
    urlToken: false,
    shortLabel: 'Stripe',
    providers: ['Stripe'],
    inboundSupported: true,
    outboundSupported: true,
    toleranceMode: 'required',
    headerSpec: 'Stripe-Signature: t=<unix>,v1=<hex>',
    keyPlaceholder: 'whsec_... (Stripe Signing Secret)',
    keyHint: 'Stripe Dashboard → Developers → Webhooks 의 Signing secret (whsec_...) 문자열 그대로 저장하세요.',
    destinationPlaceholder: 'https://receiver.example/stripe-webhook',
    suggestedInboundPort: 'stripe_event',
    suggestedOutboundPort: 'notify_stripe',
    setupSteps: [
      'Stripe Dashboard → Developers → Webhooks → Add endpoint 에 아래 수신 주소를 등록합니다.',
      '발급된 Signing secret (whsec_...) 을 이 연결의 서명 키로 저장하세요.',
    ],
  },
  linear_v1: {
    id: 'wh-linear',
    label: 'Linear 이슈 · 댓글 웹훅',
    summary: 'Linear-Signature를 검증해 이슈 생성·상태 변경·코멘트 이벤트를 받습니다.',
    popular: false,
    keywords: ['linear', '이슈', '리니어', '티켓'],
    defaultDirection: 'inbound',
    inboundId: 'linear-events',
    keyMode: 'issued',
    urlToken: false,
    shortLabel: 'Linear',
    providers: ['Linear'],
    inboundSupported: true,
    outboundSupported: true,
    toleranceMode: 'optional',
    outboundSpec: 'Linear-Signature · Linear-Delivery',
    headerSpec: 'Linear-Signature: <hex> · Linear-Delivery (webhookTimestamp 선택 검증)',
    keyPlaceholder: 'lin_wh_... (Linear Signing Secret)',
    keyHint: 'Linear Settings → API → Webhooks 의 Signing secret을 그대로 저장하세요.',
    destinationPlaceholder: 'https://receiver.example/linear-webhook',
    suggestedInboundPort: 'linear_event',
    suggestedOutboundPort: 'notify_linear',
    setupSteps: [
      'Linear Settings → API → Webhooks → New webhook 에 아래 수신 주소를 등록합니다.',
      '표시된 Signing secret 을 이 연결의 서명 키로 저장하세요.',
    ],
  },
  cloudevents_v1: {
    ...cloudEvent,
    id: 'wh-cloudevents', inboundId: 'cloud-events', suggestedInboundPort: 'cloud_event',
    label: 'CloudEvents · Bearer', shortLabel: 'CloudEvents · Bearer',
    summary: 'JSON 또는 ce-* 헤더로 이벤트를 받고 발생 시각과 재수신을 확인합니다.',
    keywords: ['cloudevents', 'cloud events', '클라우드', 'ce-source', 'binary', 'structured', 'bearer'],
    headerSpec: 'Authorization: Bearer <token> · application/cloudevents+json 또는 ce-*',
    keyPlaceholder: '공유 토큰 입력 또는 랜덤 생성',
    keyHint: '발신기가 Authorization 헤더에 넣을 토큰입니다. HTTPS 주소를 사용하세요.',
    setupSteps: [
      '발신기에 수신 주소와 Authorization: Bearer <저장한 토큰>을 설정합니다.',
      ...cloudSteps,
      '바이너리 모드에서는 ce-specversion, ce-source, ce-id, ce-type 헤더와 데이터 본문을 보내세요.',
    ],
  },
  cloudevents_hmac_v1: {
    ...cloudEvent,
    id: 'wh-cloudevents-hmac', inboundId: 'cloud-events-signed', suggestedInboundPort: 'cloud_event_signed',
    label: 'CloudEvents · HMAC', shortLabel: 'CloudEvents · HMAC',
    summary: '공유 키로 서명한 CloudEvents JSON 본문을 받습니다.',
    keywords: ['cloudevents', 'cloud events', '클라우드', 'hmac', 'sha256', 'structured', '서명'],
    headerSpec: 'X-Signature-256: sha256=<hex> · application/cloudevents+json',
    keyPlaceholder: 'HMAC 공유 키 입력 또는 랜덤 생성',
    keyHint: '발신기가 전체 JSON 본문을 서명할 때 사용하는 키입니다.',
    setupSteps: [
      '발신기와 같은 키를 저장합니다. 전송할 본문 전체를 HMAC-SHA256으로 서명하고 X-Signature-256: sha256=<hex> 헤더에 넣으세요.',
      ...cloudSteps,
    ],
  },
  vercel_v1: {
    id: 'wh-vercel',
    label: 'Vercel 배포 알림',
    shortLabel: 'Vercel',
    summary: '배포가 끝나거나 실패할 때 프로젝트 이벤트를 받습니다.',
    providers: ['Vercel'],
    popular: false,
    keywords: ['deployment', 'preview', '배포', '빌드', '버셀'],
    defaultDirection: 'inbound',
    inboundId: 'vercel-events',
    keyMode: 'issued',
    urlToken: false,
    inboundSupported: true,
    outboundSupported: false,
    toleranceMode: 'forbidden',
    headerSpec: 'X-Vercel-Signature · HMAC-SHA1',
    keyPlaceholder: 'Vercel Webhook Secret',
    keyHint: 'Vercel이 발급한 Webhook Secret을 저장하세요.',
    destinationPlaceholder: '',
    suggestedInboundPort: 'vercel_event',
    suggestedOutboundPort: '',
    setupSteps: [
      'Vercel의 팀 설정에서 Webhooks를 열고 수신 주소를 등록합니다.',
      '알림을 받을 프로젝트와 배포 이벤트를 고르고 발급된 Secret을 이 연결에 저장하세요.',
    ],
  },
  hmac_sha256_v1: {
    id: 'wh-hmac',
    label: 'Shopify · Sentry · 범용 HMAC',
    summary: 'Hex·Base64 HMAC-SHA256 서명 헤더를 자동 인식해 다양한 SaaS와 사내 서버 이벤트를 수신합니다.',
    popular: false,
    keywords: ['shopify', 'sentry', 'hmac', 'sha256', 'custom'],
    defaultDirection: 'inbound',
    inboundId: 'hmac-hook',
    keyMode: 'mixed',
    urlToken: false,
    shortLabel: 'HMAC-256',
    providers: ['Shopify', 'Sentry', 'Custom HMAC'],
    inboundSupported: true,
    outboundSupported: true,
    toleranceMode: 'forbidden',
    outboundSpec: 'X-Signature-256 · X-Delivery-Id',
    headerSpec: 'X-Signature-256 · X-Hub-Signature-256 · X-Shopify-Hmac-Sha256 · Sentry-Hook-Signature',
    keyPlaceholder: '공유 HMAC-SHA256 시크릿 문자열',
    keyHint: 'Shopify와 Sentry는 앱의 Client Secret을 붙여 넣으세요. 직접 구현한 발신기에는 공유 키를 생성할 수 있습니다.',
    destinationPlaceholder: 'https://receiver.example/hmac-webhook',
    suggestedInboundPort: 'hmac_event',
    suggestedOutboundPort: 'send_hmac',
    setupSteps: [
      'Shopify는 앱의 Client secret, Sentry는 통합의 Client Secret을 사용합니다.',
      '수신 주소를 등록한 뒤 같은 키를 MASC에 저장하세요. 직접 구현한 발신기는 X-Signature-256을 사용할 수 있습니다.',
    ],
  },
  standard_v1: {
    id: 'wh-standard',
    label: 'Standard Webhooks · Svix · Clerk · Resend · OpenAI',
    summary: '표준 Webhook의 ID, 시각과 서명을 확인해 이벤트를 받습니다.',
    popular: false,
    keywords: ['standard', 'svix', 'clerk', 'resend', 'openai', 'whsec'],
    defaultDirection: 'inbound',
    inboundId: 'standard-hook',
    keyMode: 'mixed',
    urlToken: false,
    shortLabel: 'Standard',
    providers: ['Standard Webhooks', 'Svix', 'Clerk', 'Resend', 'OpenAI'],
    inboundSupported: true,
    outboundSupported: true,
    toleranceMode: 'required',
    outboundSpec: 'webhook-id · webhook-timestamp · webhook-signature',
    headerSpec: 'webhook-id · webhook-timestamp · webhook-signature 또는 svix-id · svix-timestamp · svix-signature',
    keyPlaceholder: 'whsec_... (Base64 24~64바이트)',
    keyHint: '서비스가 발급한 whsec_<base64> 키를 입력하세요. 직접 구현한 발신기에는 공유 키를 생성할 수 있습니다.',
    destinationPlaceholder: 'https://receiver.example/standard-webhook',
    suggestedInboundPort: 'standard_event',
    suggestedOutboundPort: 'send_standard',
    setupSteps: [
      'Svix / Clerk / Resend / OpenAI 웹훅 설정에 아래 수신 주소를 등록합니다.',
      '발급된 whsec_<base64> 시크릿을 그대로 서명 키로 저장하세요.',
    ],
  },
  masc_v1: {
    id: 'wh-masc',
    label: 'MASC 전용 서명 릴레이',
    summary: '다른 MASC 인스턴스나 사내 스크립트에서 X-MASC-Signature 봉투로 안전하게 이벤트를 중계합니다.',
    popular: false,
    keywords: ['masc', 'relay', '릴레이', '서명', '커스텀'],
    defaultDirection: 'inbound',
    inboundId: 'masc-relay',
    keyMode: 'shared',
    urlToken: false,
    shortLabel: 'MASC',
    providers: ['MASC Relay'],
    inboundSupported: true,
    outboundSupported: true,
    toleranceMode: 'forbidden',
    headerSpec: 'X-MASC-Signature: sha256=<hex> · {"delivery_id","payload"}',
    keyPlaceholder: '서명 키 문자열 입력 또는 랜덤 생성',
    keyHint: 'MASC 인스턴스 간 릴레이나 엄격한 delivery_id 서명 봉투가 필요할 때 사용하세요.',
    destinationPlaceholder: 'https://masc.example/api/v1/lane-webhooks/webhook/incoming',
    suggestedInboundPort: 'received',
    suggestedOutboundPort: 'send',
    setupSteps: [
      '송신 측에 아래 수신 주소와 저장한 서명 키를 전달합니다.',
      '아래 테스트 curl 명령으로 웹훅 접수 여부를 확인하세요.',
    ],
  },
} as const satisfies Record<string, WebhookProtocolInfo>

export type WebhookProtocol = keyof typeof catalog
export const WEBHOOK_PROTOCOL_INFO: Readonly<Record<WebhookProtocol, WebhookProtocolInfo>> = catalog
export const WEBHOOK_PROTOCOLS = Object.keys(catalog) as readonly WebhookProtocol[]

export function isCloudEventProtocol(protocol: string) {
  return protocol === 'cloudevents_v1' || protocol === 'cloudevents_hmac_v1'
}

export function webhookSupports(protocol: WebhookProtocol, direction: 'inbound' | 'outbound') {
  const info = WEBHOOK_PROTOCOL_INFO[protocol]
  return direction === 'inbound' ? info.inboundSupported : info.outboundSupported
}

export function webhookDefaults(protocol: WebhookProtocol, direction: 'inbound' | 'outbound') {
  const info = WEBHOOK_PROTOCOL_INFO[protocol]
  const port = direction === 'inbound' ? info.suggestedInboundPort : info.suggestedOutboundPort
  return { port, id: direction === 'inbound' ? info.inboundId : port.replaceAll('_', '-') }
}

export function webhookGuide(protocol: WebhookProtocol, direction: Direction, customSender = false): WebhookProtocolInfo {
  const info = WEBHOOK_PROTOCOL_INFO[protocol]
  if (direction === 'inbound' && info.keyMode === 'mixed' && customSender) {
    const headerSpec = info.outboundSpec ?? info.headerSpec
    return {
      ...info, headerSpec, keyMode: 'shared', label: `${info.shortLabel} 직접 만든 발신기`,
      summary: '발신기에 같은 키를 저장하고 원본 요청을 서명하세요.',
      keyHint: '직접 만든 발신기와 이 연결에서만 사용할 키입니다.',
      setupSteps: [
        '직접 만든 발신기에 수신 URL과 이 연결의 공유 키를 저장하세요.',
        `${headerSpec} 헤더를 사용해 이벤트를 보내고 수신 기록을 확인하세요.`,
      ],
    }
  }
  if (direction === 'inbound' || !info.outboundSupported || !info.inboundSupported) return info
  const headerSpec = info.outboundSpec ?? info.headerSpec
  if (info.urlToken) {
    return {
      ...info, headerSpec, providers: ['Slack Incoming Webhook'], keyMode: 'approval',
      label: 'Slack 채널 알림', summary: '저장한 Incoming Webhook 주소로 채널 메시지를 보냅니다.',
      keyPlaceholder: '발신 승인용 키',
      keyHint: '토큰은 대상 URL에 포함됩니다. MASC의 발신 승인용 키를 생성해 저장하세요.',
      setupSteps: [
        'Slack 앱의 Incoming Webhooks에서 채널과 대상 URL을 확인하세요.',
        '연결된 출력에서 이벤트를 보내고 Slack에서 메시지를 확인하세요.',
      ],
    }
  }
  return {
    ...info, headerSpec, providers: [`${info.shortLabel} 형식의 수신 서버`], keyMode: 'shared',
    label: `${info.shortLabel} 형식으로 발신`,
    summary: `지정한 서버에 ${headerSpec} 헤더를 포함한 POST 요청을 보냅니다.`,
    keyHint: '수신 서버가 검증할 키와 동일한 값을 저장하세요.',
    keyPlaceholder: protocol === 'standard_v1' ? info.keyPlaceholder : '수신 서버와 공유할 키',
    setupSteps: [
      `발신 대상이 ${headerSpec} 형식으로 요청을 검증하도록 같은 키를 저장하세요.`,
      '연결한 출력에서 이벤트를 보내고 대상 서버의 수신 기록을 확인하세요.',
    ],
  }
}

export function needsWebhookKey(mode: KeyMode, customSender = false): boolean {
  return mode === 'issued' || (mode === 'mixed' && !customSender)
}

export function webhookKeyPrompt(mode: KeyMode) {
  switch (mode) {
    case 'issued': return { action: null, hint: '' }
    case 'approval': return { action: '승인 키 생성', hint: '호스트가 발신을 승인하는 데 쓰는 키입니다. 외부에 복사할 필요가 없습니다.' }
    case 'mixed': return { action: '직접 만든 발신기용 키 생성', hint: '직접 만든 발신기에만 이 키를 복사하세요. 외부 서비스에는 해당 서비스가 발급한 키를 사용하세요.' }
    case 'shared': return { action: '랜덤 키 생성', hint: '저장 전에 키를 복사하고 상대편에도 같은 키를 등록하세요.' }
  }
}

export function webhookTolerance(protocol: WebhookProtocol, direction: Direction): string {
  return direction === 'inbound' && WEBHOOK_PROTOCOL_INFO[protocol].toleranceMode !== 'forbidden'
    ? String(DEFAULT_STANDARD_TOLERANCE_SECONDS)
    : ''
}

export function uniqueWebhookName(base: string, existing: ReadonlySet<string>, separator: '-' | '_'): string {
  if (!existing.has(base)) return base
  let n = 2
  while (existing.has(`${base}${separator}${n}`)) n += 1
  return `${base}${separator}${n}`
}

export function freeWebhookPort(base: string, direction: Direction,
  bindings: readonly { direction: Direction, port: string }[]): string {
  return uniqueWebhookName(base, new Set(bindings.filter(b => b.direction === direction).map(b => b.port)), '_')
}

export interface WebhookPresetTemplate {
  readonly key: string
  readonly label: string
  readonly direction: 'inbound' | 'outbound'
  readonly protocol: WebhookProtocol
  readonly defaultId: string
  readonly defaultPort: string
  readonly defaultDestination?: string
}

function preset(protocol: WebhookProtocol, key: string, direction: 'inbound' | 'outbound', label: string,
  defaultDestination?: string): WebhookPresetTemplate {
  const { port, id } = webhookDefaults(protocol, direction)
  return { protocol, key, direction, label, defaultId: id, defaultPort: port, defaultDestination }
}

export const WEBHOOK_QUICK_PRESETS: readonly WebhookPresetTemplate[] = [
  preset('github_v1', 'github-in', 'inbound', 'GitHub 수신'),
  preset('stripe_v1', 'stripe-in', 'inbound', 'Stripe 수신'),
  preset('slack_v1', 'slack-in', 'inbound', 'Slack 이벤트 수신'),
  preset('linear_v1', 'linear-in', 'inbound', 'Linear 수신'),
  preset('cloudevents_v1', 'cloud-in', 'inbound', 'CloudEvents · Bearer 수신'),
  preset('cloudevents_hmac_v1', 'cloud-hmac-in', 'inbound', 'CloudEvents · HMAC 수신'),
  preset('vercel_v1', 'vercel-in', 'inbound', 'Vercel 수신'),
  preset('standard_v1', 'standard-in', 'inbound', 'Svix · Resend 수신'),
  preset('bearer_v1', 'gitlab-in', 'inbound', 'GitLab · 공유 토큰 수신'),
  preset('hmac_sha256_v1', 'hmac-in', 'inbound', 'Shopify · Sentry 수신'),
  preset('slack_v1', 'slack-out', 'outbound', 'Slack 채널 발신', 'https://hooks.slack.com/services/'),
  preset('discord_v1', 'discord-out', 'outbound', 'Discord 채널 발신', 'https://discord.com/api/webhooks/'),
]
