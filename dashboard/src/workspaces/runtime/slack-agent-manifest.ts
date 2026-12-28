// Each Keeper uses a distinct Slack app created from this manifest.

/** How long a screen says the manifest was copied, or could not be. */
export const MANIFEST_COPY_NOTICE_MS = 2000

// Verify the bot, enable Agent View, receive a direct mention or bot DM
// (including a one-use code), then reply. No channel history is needed here.
export const SLACK_REQUIRED_BOT_SCOPES: readonly string[] = [
  'assistant:write', 'chat:write', 'app_mentions:read', 'im:history', 'users:read',
]

// A read scope for a directory never selects the corresponding message event.
// Keep the event and its authorizing scope in the same row.
export const SLACK_BOT_OPTIONS = [
  { scope: 'im:read', label: '봇과의 DM 정보 확인', selected: true },
  { scope: 'channels:history', label: '참여한 공개 채널의 일반 글과 스레드 답글 받기', selected: true, event: 'message.channels' },
  { scope: 'files:read', label: '첨부파일 읽기', selected: true },
  { scope: 'files:write', label: '첨부파일 보내기', selected: true },
  { scope: 'reactions:write', label: '이모지로 진행 상태 표시하기', selected: true },
  { scope: 'channels:read', label: '공개 채널 이름과 멤버 확인', selected: false },
  { scope: 'groups:read', label: '참여한 비공개 채널 이름과 멤버 확인', selected: false },
  { scope: 'groups:history', label: '참여한 비공개 채널의 글 받기', selected: false, event: 'message.groups' },
  { scope: 'mpim:read', label: '참여한 그룹 DM 정보 확인', selected: false },
  { scope: 'mpim:history', label: '참여한 그룹 DM의 글 받기', selected: false, event: 'message.mpim' },
  { scope: 'usergroups:read', label: '사용자 그룹의 @이름 표시 (봇 호출과 별개)', selected: false },
  { scope: 'reactions:read', label: '메시지에 달린 반응 받기', selected: false, event: 'reaction_added' },
  { scope: 'emoji:read', label: '워크스페이스 이모지 목록 읽기', selected: false },
] as const

export type SlackBotOption = (typeof SLACK_BOT_OPTIONS)[number]['scope']

export function defaultSlackOptions(): ReadonlySet<SlackBotOption> {
  return new Set(SLACK_BOT_OPTIONS.filter(option => option.selected).map(option => option.scope))
}

const agent = {
  display_information: { name: 'MASC Keeper' },
  features: {
    agent_view: {
      agent_description: 'MASC Keeper agent',
      suggested_prompts: [
        { title: '현재 상태 요약', message: '지금 진행 중인 작업을 요약해줘' },
      ],
    },
    app_home: {
      home_tab_enabled: false,
      messages_tab_enabled: true,
      messages_tab_read_only_enabled: false,
      agent_tasks_enabled: true,
    },
    bot_user: { display_name: 'masc-keeper', always_online: true },
  },
}

export function slackAgentManifestJson(selected: ReadonlySet<SlackBotOption>): string {
  const options = SLACK_BOT_OPTIONS.filter(option => selected.has(option.scope))
  const bot = [...SLACK_REQUIRED_BOT_SCOPES, ...options.map(option => option.scope)]
  const events = [
    'app_mention', 'message.im', 'agent_session_stopped', 'app_home_opened',
    'app_context_changed', 'agent_session_title_changed',
    ...options.flatMap(option => 'event' in option ? [option.event] : []),
  ]
  return JSON.stringify({
    ...agent,
    oauth_config: { scopes: { bot } },
    settings: {
      socket_mode_enabled: true,
      interactivity: { is_enabled: true },
      event_subscriptions: { bot_events: events },
    },
  }, null, 2)
}

export const SLACK_AGENT_MANIFEST_JSON = slackAgentManifestJson(defaultSlackOptions())
