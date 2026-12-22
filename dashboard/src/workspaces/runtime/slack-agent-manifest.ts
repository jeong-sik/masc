// The Slack app manifest an operator pastes into api.slack.com/apps to make
// a Slack app for MASC: the shared bot or one Keeper's own bot.

/** How long a screen says the manifest was copied, or could not be. */
export const MANIFEST_COPY_NOTICE_MS = 2000

const SLACK_AGENT_MANIFEST = {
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
  oauth_config: {
    scopes: {
      bot: [
        'assistant:write',
        'chat:write',
        'app_mentions:read',
        'im:history',
        'im:read',
        'channels:history',
        'channels:read',
        'groups:history',
        'groups:read',
        'mpim:history',
        'mpim:read',
        'reactions:read',
        'reactions:write',
        'emoji:read',
        'users:read',
        'usergroups:read',
        'files:read',
        'files:write',
      ],
    },
  },
  settings: {
    socket_mode_enabled: true,
    interactivity: { is_enabled: true },
    event_subscriptions: {
      bot_events: [
        'app_mention',
        'message.im',
        'message.channels',
        'message.groups',
        'message.mpim',
        'reaction_added',
        'agent_session_stopped',
        'app_home_opened',
        'app_context_changed',
        'agent_session_title_changed',
      ],
    },
  },
}

export const SLACK_AGENT_MANIFEST_JSON = JSON.stringify(SLACK_AGENT_MANIFEST, null, 2)

/** The bot scopes the manifest asks for: an app missing any of them shows it. */
export const SLACK_AGENT_BOT_SCOPES: readonly string[] = SLACK_AGENT_MANIFEST.oauth_config.scopes.bot

/** What the manifest turns on, counted from it for the setup guide. */
export const SLACK_AGENT_BOT_SCOPE_COUNT = SLACK_AGENT_BOT_SCOPES.length
export const SLACK_AGENT_BOT_EVENT_COUNT =
  SLACK_AGENT_MANIFEST.settings.event_subscriptions.bot_events.length
