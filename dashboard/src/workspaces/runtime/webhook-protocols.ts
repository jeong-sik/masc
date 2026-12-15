// The editor, Patchbay wizard, quick presets and Keeper inventory use
// these same directions, public labels and suggested ports.
export type ToleranceMode = 'required' | 'optional' | 'forbidden'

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
  readonly providerKey: boolean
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

const catalog = {
  github_v1: {
    id: 'wh-github',
    label: 'GitHub · Gitea · Forgejo',
    summary: 'PR, 댓글, 푸시, 이슈, CI 이벤트를 패치에 연결합니다.',
    popular: true,
    keywords: ['github', 'gitea', 'forgejo', 'pr', 'push', 'issue', 'webhook', '깃헙'],
    defaultDirection: 'inbound',
    inboundId: 'github-events',
    providerKey: false,
    urlToken: false,
    shortLabel: 'GitHub',
    providers: ['GitHub', 'Gitea', 'Forgejo'],
    inboundSupported: true,
    outboundSupported: true,
    toleranceMode: 'forbidden',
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
    label: 'Slack 채널 알림 / Events API',
    summary: 'Keeper 결과를 Slack 채널로 바로 보내거나(발신), Slack 멘션·메시지로 깨울 수 있습니다(수신).',
    popular: true,
    keywords: ['slack', '슬랙', '알림', '멘션', 'incoming webhook', 'events api'],
    defaultDirection: 'outbound',
    inboundId: 'slack-events',
    providerKey: true,
    urlToken: true,
    shortLabel: 'Slack',
    providers: ['Slack Events API', 'Slack Incoming Webhook'],
    inboundSupported: true,
    outboundSupported: true,
    toleranceMode: 'required',
    headerSpec: 'X-Slack-Request-Timestamp + X-Slack-Signature: v0=<hex> (url_verification 자동 응답)',
    keyPlaceholder: 'Slack Signing Secret 입력 또는 랜덤 생성',
    keyHint: '수신은 Slack App의 Signing Secret을, Slack Incoming Webhook 발신은 승인용 랜덤 키를 생성해 저장하세요.',
    destinationPlaceholder: 'https://hooks.slack.com/services/T000/B000/XXXX',
    suggestedInboundPort: 'slack_event',
    suggestedOutboundPort: 'notify_slack',
    setupSteps: [
      '발신: Slack App → Incoming Webhooks 에서 받은 https://hooks.slack.com/services/... URL을 입력하면 완료됩니다.',
      '수신: Slack App → Event Subscriptions → Request URL 에 아래 수신 주소를 넣고 Signing Secret 을 키로 저장하세요 (url_verification 자동 응답).',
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
    providerKey: false,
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
    providerKey: false,
    urlToken: false,
    shortLabel: 'Bearer/Token',
    providers: ['GitLab', 'Grafana', 'Alertmanager', 'n8n', '사용자 지정 인증 헤더'],
    inboundSupported: true,
    outboundSupported: true,
    toleranceMode: 'forbidden',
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
    providerKey: true,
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
    providerKey: true,
    urlToken: false,
    shortLabel: 'Linear',
    providers: ['Linear'],
    inboundSupported: true,
    outboundSupported: true,
    toleranceMode: 'optional',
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
    providerKey: true,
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
    providerKey: false,
    urlToken: false,
    shortLabel: 'HMAC-256',
    providers: ['Shopify', 'Sentry', 'Custom HMAC'],
    inboundSupported: true,
    outboundSupported: true,
    toleranceMode: 'forbidden',
    headerSpec: 'X-Signature-256 · X-Hub-Signature-256 · X-Shopify-Hmac-Sha256 · Sentry-Hook-Signature',
    keyPlaceholder: '공유 HMAC-SHA256 시크릿 문자열',
    keyHint: 'Hex·sha256=Hex·Base64 형식의 HMAC-SHA256 서명 헤더를 자동 인식합니다.',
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
    providerKey: true,
    urlToken: false,
    shortLabel: 'Standard',
    providers: ['Standard Webhooks', 'Svix', 'Clerk', 'Resend', 'OpenAI'],
    inboundSupported: true,
    outboundSupported: true,
    toleranceMode: 'required',
    headerSpec: 'webhook-id · webhook-timestamp · webhook-signature 또는 svix-id · svix-timestamp · svix-signature',
    keyPlaceholder: 'whsec_... (Base64 24~64바이트)',
    keyHint: 'Standard Webhooks 1.0 규격의 whsec_<base64> 대칭 키를 입력하세요.',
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
    providerKey: false,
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

export function webhookSupports(protocol: WebhookProtocol, direction: 'inbound' | 'outbound') {
  const info = WEBHOOK_PROTOCOL_INFO[protocol]
  return direction === 'inbound' ? info.inboundSupported : info.outboundSupported
}

export function webhookDefaults(protocol: WebhookProtocol, direction: 'inbound' | 'outbound') {
  const info = WEBHOOK_PROTOCOL_INFO[protocol]
  const port = direction === 'inbound' ? info.suggestedInboundPort : info.suggestedOutboundPort
  return { port, id: direction === 'inbound' ? info.inboundId : port.replaceAll('_', '-') }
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
  preset('vercel_v1', 'vercel-in', 'inbound', 'Vercel 수신'),
  preset('standard_v1', 'standard-in', 'inbound', 'Svix · Resend 수신'),
  preset('bearer_v1', 'gitlab-in', 'inbound', 'GitLab · 공유 토큰 수신'),
  preset('hmac_sha256_v1', 'hmac-in', 'inbound', 'Shopify · Sentry 수신'),
  preset('slack_v1', 'slack-out', 'outbound', 'Slack 채널 발신', 'https://hooks.slack.com/services/'),
  preset('discord_v1', 'discord-out', 'outbound', 'Discord 채널 발신', 'https://discord.com/api/webhooks/'),
]
