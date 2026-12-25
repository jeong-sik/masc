import type { BilingualCopy } from '../../lib/copy'
import type { ResolvedRoute } from '../../routes/router'

/** Values a settings page lists under one heading. */
export interface SettingsSectionSpec {
  readonly id: string
  readonly title: BilingualCopy
  /** Tables of runtime.toml, and single keys that go ahead of the rest of their table. */
  readonly holds: readonly string[]
  /** Starts closed: a person rarely has a reason to change these. */
  readonly closed?: true
  /** What a person does somewhere else before these values matter. */
  readonly note?: BilingualCopy
}

export interface SettingsPageSpec {
  readonly id: string
  readonly title: BilingualCopy
  /** What a person changes here, in one sentence. */
  readonly about: BilingualCopy
  readonly sections: readonly SettingsSectionSpec[]
}

/** The pages of the workspace settings in menu order. */
export const SETTINGS_PAGES = [
  {
    id: 'connectors',
    title: { ko: '외부 연결', en: 'Connections' },
    about: {
      ko: 'Slack, Discord 같은 메신저를 Keeper에게 잇습니다.',
      en: 'Connect messengers such as Slack and Discord to Keepers.',
    },
    sections: [
      { id: 'slack', title: { ko: 'Slack 연결을 확인하고 다시 잇는 시간', en: 'Checking and restoring the Slack connection' }, holds: ['slack', 'slack_socket', 'slack_events', 'slack_caches'], closed: true },
      { id: 'files', title: { ko: '메신저 파일을 주고받는 시간', en: 'Messenger file transfer timing' }, holds: ['slack_files', 'discord_files'], closed: true },
      { id: 'oauth', title: { ko: 'MASC가 밖의 서비스에 알리는 이름과 주소', en: 'Names and addresses MASC gives outside services' }, holds: ['keeper_oauth', 'mcp_client'], closed: true },
      { id: 'one-password', title: { ko: '1Password에서 시크릿 읽기', en: 'Reading secrets from 1Password' }, holds: ['one_password'], closed: true },
    ],
  },
  {
    id: 'storage',
    title: { ko: '공유 폴더', en: 'Shared folders' },
    about: { ko: 'Keeper들이 함께 쓸 폴더와 읽고 쓸 수 있는 Keeper를 정합니다.', en: 'Choose the folders Keepers share, and who may read or write each one.' },
    sections: [],
  },
  {
    id: 'repositories',
    title: { ko: 'Git 저장소', en: 'Git repositories' },
    about: { ko: 'Keeper가 일할 Git 저장소를 등록합니다.', en: 'Register the Git repositories Keepers work on.' },
    sections: [],
  },
  {
    id: 'web-search',
    title: { ko: '웹 검색', en: 'Web search' },
    about: { ko: 'Keeper가 웹에서 찾을 때 쓰는 서비스를 정합니다.', en: 'Choose the service Keepers search the web with.' },
    sections: [
      { id: 'service', title: { ko: '서비스', en: 'Services' }, note: {
        ko: '키는 이 화면에서 넣지 않습니다. 서버를 켜는 셸에 아래 이름의 환경변수로 넣고 `masc restart`로 다시 시작합니다.',
        en: 'Set each key as the environment variable named below, in the shell that runs `masc restart`.',
      }, holds: ['web_search.provider_order', 'web_search.searxng_url', 'BRAVE_SEARCH_API_KEY', 'TAVILY_API_KEY', 'EXA_API_KEY', 'OLLAMA_API_KEY', 'ZAI_API_KEY'] },
      { id: 'time', title: { ko: '시간', en: 'Time' }, holds: ['web_search.timeout_sec', 'web_search.cache_ttl_sec'] },
      { id: 'addresses', title: { ko: '서비스 주소', en: 'Service addresses' }, holds: ['web_search'], closed: true },
    ],
  },
  {
    id: 'keepers',
    title: { ko: 'Keeper · 자율 실행', en: 'Keepers & Autonomy' },
    about: { ko: 'Keeper가 스스로 일을 시작하는 때와 한 턴에 담는 것, 승인을 기다리는 방법을 정합니다.', en: 'Choose when Keepers start work by themselves, what a turn carries and how approvals wait.' },
    sections: [
      { id: 'start', title: { ko: '일을 시작하는 때', en: 'When a Keeper starts work' }, note: {
        ko: '모든 Keeper에 적용됩니다. Keeper가 깨어나거나 글을 받아 일을 시작하고 마칠 때까지가 한 턴입니다.',
        en: 'Applies to every Keeper. A turn runs from when a Keeper wakes or is written to until it is done.',
      }, holds: ['autonomous.enabled', 'reactive.enabled', 'heartbeat.interval_sec', 'autonomous.wake_prompt'] },
      { id: 'stalled', title: { ko: '모델이 답하다 멈추거나 한도에 걸렸을 때', en: 'When a model stalls or hits a limit' }, holds: ['turn.stall_retry_max', 'turn.stall_retry_interval_sec', 'heartbeat.rate_limit_backoff_cap_sec'] },
      { id: 'turn', title: { ko: '한 턴에 담는 것', en: 'What a turn carries' }, holds: ['turn.admission_max_events', 'turn.compaction_anchor_max_bytes', 'turn.own_turns_max', 'turn.own_board_posts_max', 'turn.fleet_messages_max', 'wiki_contents.enabled'] },
      { id: 'answers', title: { ko: '모델의 답', en: 'Model answers' }, holds: ['turn.enable_thinking', 'turn.temperature', 'turn.first_event_timeout_sec', 'turn.stream_idle_timeout_sec', 'turn.provider_call_deadline_sec', 'heartbeat.body_timeout_sec'] },
      { id: 'approval', title: { ko: '승인', en: 'Approvals' }, holds: ['approval'] },
      { id: 'readers', title: { ko: 'Keeper 기록을 읽는 사람', en: 'Who reads Keeper records' }, holds: ['keeper_readers', 'turn.redact_account_names'] },
      { id: 'skills', title: { ko: 'Skill', en: 'Skills' }, holds: ['skills'], closed: true },
      { id: 'patches', title: { ko: '패치 실행', en: 'Patch runs' }, holds: ['patch_walks'], closed: true },
      { id: 'fusion', title: { ko: 'Fusion', en: 'Fusion' }, holds: ['fusion', 'fusion.presets'], closed: true },
      { id: 'cycles', title: { ko: '안에서 도는 주기', en: 'Internal cycles' }, holds: ['heartbeat', 'turn', 'autonomous', 'reactive', 'bootstrap.listener_retry_interval_sec'], closed: true },
    ],
  },
  {
    id: 'memory',
    title: { ko: 'Keeper 기억', en: 'Keeper memory' },
    about: { ko: 'Keeper가 턴마다 받는 기억과 쌓아 두는 기억의 크기를 정합니다.', en: 'Choose how much memory a Keeper gets each turn and how much it keeps.' },
    sections: [
      { id: 'each-turn', title: { ko: '턴마다 보내는 기억', en: 'Memory sent each turn' }, holds: ['memory_os.recall', 'memory_os.digest_max_bytes'] },
      { id: 'made', title: { ko: '기억 만들기', en: 'Making memories' }, holds: ['memory_os.librarian', 'memory_os.read_max_turns', 'memory_os.facts_max_bytes', 'memory_os'] },
    ],
  },
  {
    id: 'prompts',
    title: { ko: '공유 프롬프트', en: 'Shared prompts' },
    about: { ko: '모든 Keeper와 내부 작업이 함께 받는 글입니다.', en: 'The text every Keeper and internal job receives.' },
    sections: [],
  },
  {
    id: 'typesafeai',
    title: { ko: '판단 맡기기 (TypeSafe AI)', en: 'Outside decisions (TypeSafe AI)' },
    about: { ko: '새 글을 볼 Keeper 고르기 같은 판단을 외부 서비스 TypeSafe AI에 맡길지 정합니다.', en: 'Choose which decisions, such as who sees a new post, go to TypeSafe AI, an outside service.' },
    sections: [
      { id: 'service', title: { ko: '서비스', en: 'Service' }, holds: ['typesafeai.enabled', 'typesafeai.destinations', 'typesafeai.excluded_keepers'] },
      { id: 'questions', title: { ko: '맡기는 판단', en: 'What it decides' }, holds: ['typesafeai.board_attention', 'typesafeai.board_attention_confidence_floor', 'typesafeai'] },
    ],
  },
  {
    id: 'media',
    title: { ko: '파일 · 이미지 · 음성', en: 'Files, Images & Voice' },
    about: { ko: '주고받는 파일, 이미지, 음성의 크기와 시간을 정합니다.', en: 'Set the size and time limits of files, images and voice.' },
    sections: [
      { id: 'attachments', title: { ko: '받는 첨부 파일', en: 'Received attachments' }, holds: ['attachments'] },
      { id: 'made', title: { ko: 'Keeper가 만들거나 건네는 파일', en: 'Files a Keeper makes or hands over' }, holds: ['generated_media', 'peer_artifact'] },
      { id: 'vision', title: { ko: '이미지 읽기', en: 'Reading images' }, holds: ['vision.max_image_bytes', 'vision.max_dimension', 'vision.max_output_tokens', 'media_readers'] },
      { id: 'voice', title: { ko: '음성', en: 'Voice' }, holds: ['voice_bridge', 'voice'] },
      { id: 'vision-retry', title: { ko: '이미지를 읽지 못했을 때', en: 'When an image cannot be read' }, holds: ['vision'], closed: true },
    ],
  },
  {
    id: 'sandbox',
    title: { ko: '샌드박스', en: 'Sandbox' },
    about: { ko: 'Keeper가 일하는 실행 환경의 크기와 격리를 정합니다.', en: 'Set the size and isolation of the environment a Keeper works in.' },
    sections: [
      { id: 'microvm', title: { ko: 'microVM에서 일하는 Keeper', en: 'Keepers in a microVM' }, note: {
        ko: 'microVM은 Keeper마다 하나씩 띄우는 작은 가상 컴퓨터입니다. 크기는 모두 Keeper 하나의 몫입니다. microVM과 Docker 가운데 어디서 일할지는 그 Keeper의 설정에서 고릅니다.',
        en: 'A microVM is a small virtual computer, one for each Keeper, and every size here is for one Keeper. The settings of each Keeper choose between a microVM and Docker.',
      }, holds: ['sandbox.microvm_memory', 'sandbox.microvm_cpus', 'sandbox.microvm_work_volume_size', 'sandbox.microvm_build_volume_size', 'sandbox.microvm_dns', 'sandbox.microvm_remove_timeout_sec'] },
      { id: 'container', title: { ko: 'Docker 컨테이너에서 일하는 Keeper', en: 'Keepers in a Docker container' }, holds: ['sandbox.memory', 'sandbox.tmpfs_size', 'sandbox.pids_limit', 'sandbox.nofile_limit'] },
      { id: 'isolation', title: { ko: '격리와 시작 전 확인', en: 'Isolation and checks before start' }, holds: ['sandbox.preflight_enabled', 'sandbox.require_rootless', 'sandbox.require_userns', 'sandbox.seccomp_profile'] },
      { id: 'ssh', title: { ko: 'SSH 서버', en: 'SSH servers' }, holds: ['exec.ssh', 'exec.ssh.endpoints', 'exec.ssh.pools', 'sandbox.ssh_preflight_disk_free_min_kib', 'sandbox.ssh_preflight_ttl_sec', 'sandbox.ssh_preflight_read_ttl_sec'], closed: true },
      { id: 'cleanup', title: { ko: 'Keeper가 남긴 폴더 정리', en: 'Cleaning up what Keepers leave' }, holds: ['workspace_cleanup'], closed: true },
      { id: 'lsp', title: { ko: '언어 서버 (LSP)', en: 'Language servers (LSP)' }, holds: ['lsp', 'lsp.servers'], closed: true },
      { id: 'tools', title: { ko: '도구와 프로그램', en: 'Tools and programs' }, holds: ['sandbox', 'official_clients', 'result_filter', 'lane_addons', 'browser', 'machines'], closed: true },
    ],
  },
  {
    id: 'server',
    title: { ko: '서버 · 네트워크', en: 'Server & Network' },
    about: { ko: '서버 주소와 인증서, 받아들이는 요청의 양을 정합니다.', en: 'Set the server address, its certificate and how many requests it takes.' },
    sections: [
      { id: 'address', title: { ko: '주소', en: 'Address' }, holds: ['transport.http_base_url', 'transport.host', 'transport.https_port', 'transport.tls_cert_file', 'transport.tls_key_file'] },
      { id: 'limits', title: { ko: '받아들이는 요청의 양', en: 'Requests it takes' }, note: {
        ko: '이보다 많이 오면 거절합니다. 요청 수가 0이면 모두 거절합니다.',
        en: 'Requests beyond these are refused. A count of 0 refuses them all.',
      }, holds: ['transport.rate_limit_per_sec', 'transport.rate_burst', 'transport.agent_rate_limit_per_sec', 'transport.agent_rate_burst', 'transport.max_body_bytes', 'transport.channel_gate_max_content_bytes'] },
      { id: 'shutdown', title: { ko: '켜고 끄기', en: 'Start and stop' }, holds: ['bootstrap', 'shutdown'] },
      { id: 'sessions', title: { ko: 'MCP 세션', en: 'MCP sessions' }, holds: ['session', 'transport.list_page_size'], closed: true },
      { id: 'dashboard', title: { ko: '대시보드', en: 'Dashboard' }, holds: ['dashboard', 'operator', 'tui', 'transport.dev_mutation_origins'], closed: true },
      { id: 'connections', title: { ko: '연결과 버퍼', en: 'Connections and buffers' }, holds: ['transport', 'host_pressure', 'supervisor'], closed: true },
    ],
  },
  {
    id: 'records',
    title: { ko: '기록 보관', en: 'Records' },
    about: { ko: '기록을 며칠 동안, 얼마나 크게 둘지 정합니다.', en: 'Choose how long records are kept and how large they get.' },
    sections: [
      { id: 'days', title: { ko: '보관하는 기간과 수', en: 'How long and how many' }, holds: ['maintenance.jsonl_retention_days', 'maintenance.runtime_manifest_retention_days', 'maintenance.terminal_schedule_retention_days', 'maintenance.task_archive_retention_days', 'maintenance.checkpoint_history_retained'] },
      { id: 'wire', title: { ko: '모델과 주고받은 원문', en: 'Raw exchanges with models' }, holds: ['wire_capture'] },
      { id: 'log', title: { ko: '서버 로그', en: 'Server log' }, holds: ['debug', 'process_memory_log'] },
      { id: 'board', title: { ko: '게시판 저장', en: 'Writing the Board' }, holds: ['board'], closed: true },
      { id: 'size', title: { ko: '기록 파일의 크기', en: 'Size of record files' }, holds: ['metrics'], closed: true },
      { id: 'otel', title: { ko: '밖으로 보내기 (OpenTelemetry)', en: 'Sending out (OpenTelemetry)' }, holds: ['otel'], closed: true },
      { id: 'cycles', title: { ko: '정리하고 확인하는 주기', en: 'Cleanup and check cycles' }, holds: ['maintenance', 'repositories'], closed: true },
    ],
  },
  {
    id: 'file',
    title: { ko: '설정 파일', en: 'Settings file' },
    about: { ko: 'runtime.toml을 직접 고치고, 다시 시작하지 않고 바꾸는 값을 고칩니다.', en: 'Edit runtime.toml itself, and the values that change without a restart.' },
    sections: [],
  },
] as const satisfies readonly SettingsPageSpec[]

export type SettingsPageId = (typeof SETTINGS_PAGES)[number]['id']

/** The section of an address that opens the values which change without a restart. */
export const PARAMS_SECTION = 'params'

/** The page a settings address opens; undefined is the home. */
export function settingsPageOf(route: Pick<ResolvedRoute, 'subroute' | 'query'>): (typeof SETTINGS_PAGES)[number] | undefined {
  const named = route.subroute === 'runtime' ? route.query.section : route.subroute
  const id = named === 'toml' || named === PARAMS_SECTION ? 'file' : named
  return SETTINGS_PAGES.find((page) => page.id === id)
}

/** Values the connection cards set. A card changes when Slack or Discord answers as a live value, which the server
 *  uses ahead of the one in the file. */
export const EDITED_ON_CONNECTION_CARDS: ReadonlySet<string> = new Set([
  'slack.enabled', 'slack.trigger_policy', 'discord.enabled', 'discord.trigger_policy', 'telegram.enabled',
  'imessage.enabled', 'imessage.reply_mode', 'imessage.poll_interval_sec', 'imessage.chat_db_path',
  'imessage.self_chat_guid', 'imessage.cursor_path',
])

/** The page a table goes to when no section names it, by the server's category. */
export const PAGE_OF_SERVER_CATEGORY: Readonly<Record<string, SettingsPageId>> = {
  runtime_providers: 'connectors',
  economy_connectors: 'connectors',
  routing_failover: 'keepers',
  keepers_autonomy: 'keepers',
  memory_knowledge: 'memory',
  sandbox_infra: 'sandbox',
  observability_ops: 'records',
}
