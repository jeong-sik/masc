import { NAV_SUBTAB_COPY, type BilingualCopy } from '../../lib/copy'
import { ROUTE } from '../../routes/paths'
import type { ResolvedRoute } from '../../routes/router'
import {
  SETTINGS_PAGE_TITLES,
  settingsPageIdOf,
  settingsPagePath,
  settingsPageTitle,
  type SettingsPageId,
} from './settings-page-titles'

export { settingsPagePath, settingsPageTitle, type SettingsPageId }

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
  /** The part of the menu it stands in. The settings file has none: it holds the settings of every page. */
  readonly group?: keyof typeof SETTINGS_GROUPS
  /** The address of a page that stands under another menu. The settings list it, and open it there. */
  readonly path?: string
  readonly sections: readonly SettingsSectionSpec[]
}

/** What the pages of one part of the menu are about. */
const SETTINGS_GROUPS = {
  connections: { ko: '연결', en: 'Connections' },
  keepers: { ko: 'Keeper', en: 'Keepers' },
  server: { ko: '서버', en: 'Server' },
  elsewhere: { ko: '다른 메뉴에서 정하는 것', en: 'Set under other menus' },
} as const satisfies Record<string, BilingualCopy>

export const settingsGroupTitle = (group: SettingsPageSpec['group']): BilingualCopy | null =>
  group === undefined ? null : SETTINGS_GROUPS[group]

/** The parts of a menu, in the order of its entries. */
export function inGroups<T extends { readonly group: string | null }>(items: readonly T[]): readonly { readonly title: string | null; readonly items: readonly T[] }[] {
  const parts: { readonly title: string | null; readonly items: T[] }[] = []
  for (const item of items) {
    const last = parts.at(-1)
    if (last !== undefined && last.title === item.group) last.items.push(item)
    else parts.push({ title: item.group, items: [item] })
  }
  return parts
}

/** The pages of the workspace settings in menu order. */
export const SETTINGS_PAGES = [
  {
    id: 'connectors',
    group: 'connections',
    title: SETTINGS_PAGE_TITLES.connectors,
    about: {
      ko: 'Slack, Discord 같은 메신저와 웹훅을 Keeper에게 잇고, 메신저에서 오가는 글과 파일의 한도를 정합니다.',
      en: 'Connect messengers such as Slack and Discord, and webhooks, to Keepers, and limit the messages and files that pass through a messenger.',
    },
    sections: [
      { id: 'slack', title: { ko: 'Slack 연결을 확인하고 다시 잇는 시간', en: 'Checking and restoring the Slack connection' }, holds: ['slack', 'slack_socket', 'slack_events', 'slack_caches'], closed: true },
      { id: 'files', title: { ko: '메신저 글과 파일', en: 'Messenger messages and files' }, holds: ['transport.channel_gate_max_content_bytes', 'transport.connector_preview_interval_sec', 'slack_files', 'discord_files'], closed: true },
    ],
  },
  {
    id: 'storage',
    group: 'connections',
    title: SETTINGS_PAGE_TITLES.storage,
    about: { ko: 'Keeper들이 함께 쓸 폴더와 읽고 쓸 수 있는 Keeper를 정합니다.', en: 'Choose the folders Keepers share, and who may read or write each one.' },
    sections: [],
  },
  {
    id: 'repositories',
    group: 'connections',
    title: SETTINGS_PAGE_TITLES.repositories,
    about: { ko: 'Keeper가 일할 Git 저장소를 등록합니다.', en: 'Register the Git repositories Keepers work on.' },
    sections: [
      { id: 'sync', title: { ko: '자동 동기화', en: 'Automatic sync' }, holds: ['maintenance.repo_sync_interval_sec'], closed: true },
    ],
  },
  {
    id: 'web-search',
    group: 'connections',
    title: SETTINGS_PAGE_TITLES['web-search'],
    about: { ko: 'Keeper가 웹에서 찾을 때 쓰는 서비스를 정합니다.', en: 'Choose the service Keepers search the web with.' },
    sections: [
      { id: 'service', title: { ko: '서비스', en: 'Services' }, note: {
        ko: '키는 이 화면에 넣지 않습니다. 서버를 켜는 셸에 아래 이름의 환경변수로 넣고 `masc restart`로 다시 시작합니다.',
        en: 'Set each key as the environment variable named below, in the shell that runs `masc restart`.',
      }, holds: ['web_search.provider_order', 'web_search.searxng_url', 'BRAVE_SEARCH_API_KEY', 'TAVILY_API_KEY', 'EXA_API_KEY', 'OLLAMA_API_KEY', 'ZAI_API_KEY'] },
      { id: 'time', title: { ko: '시간', en: 'Time' }, holds: ['web_search.timeout_sec', 'web_search.cache_ttl_sec'] },
      { id: 'addresses', title: { ko: '서비스 주소', en: 'Service addresses' }, holds: ['web_search'], closed: true },
    ],
  },
  {
    id: 'keepers',
    group: 'keepers',
    title: SETTINGS_PAGE_TITLES.keepers,
    about: { ko: '모든 Keeper가 스스로 일을 시작하는 때, 한 턴에 담는 것, 대화가 길어질 때 남기는 것을 정합니다.', en: 'Choose when Keepers start work by themselves, what a turn carries, and what stays of a long conversation.' },
    sections: [
      { id: 'start', title: { ko: '일을 시작하는 때', en: 'When a Keeper starts work' }, note: {
        ko: '모든 Keeper에 적용됩니다. Keeper가 깨어나거나 글을 받아 일을 시작하고 마칠 때까지가 한 턴입니다.',
        en: 'Applies to every Keeper. A turn runs from when a Keeper wakes or is written to until it is done.',
      }, holds: ['autonomous.enabled', 'reactive.enabled', 'heartbeat.interval_sec', 'autonomous.wake_prompt'] },
      { id: 'turn', title: { ko: '한 턴에 담는 것', en: 'What a turn carries' }, holds: ['turn.admission_max_events', 'turn.compaction_anchor_max_bytes', 'official_clients.context_rollover_threshold', 'official_clients.compaction_keep_ratio', 'turn.own_turns_max', 'turn.own_calls_per_turn', 'turn.own_board_posts_max', 'turn.fleet_messages_max'] },
      { id: 'patches', title: { ko: '패치 실행', en: 'Patch runs' }, holds: ['patch_walks'], closed: true },
      { id: 'boot', title: { ko: 'Keeper를 켜고 다시 켜기', en: 'Starting Keepers, and starting them again' }, holds: ['bootstrap.keeper_retry_sec', 'supervisor'], closed: true },
      { id: 'quiet', title: { ko: '조용한 Keeper 알리기와 활동 요약', en: 'Noticing a quiet Keeper, and activity summaries' }, holds: ['dashboard.keeper_action_stale_sec', 'dashboard.agent_stuck_threshold_sec', 'dashboard.activity_summary_rows'], closed: true },
      { id: 'cycles', title: { ko: '안에서 도는 주기', en: 'Internal cycles' }, holds: ['heartbeat', 'turn', 'autonomous', 'reactive', 'maintenance.schedule_runner_interval_sec'], closed: true },
    ],
  },
  {
    id: 'access',
    group: 'keepers',
    title: SETTINGS_PAGE_TITLES.access,
    about: { ko: '도구를 쓰기 전의 승인, 시크릿을 읽는 곳, 서비스 로그인을 기다리는 시간, Keeper 기록을 읽는 사람, 접근 변경을 몇 개까지 보일지 정합니다.', en: 'Set how approvals wait, where secrets are read from, how long a sign-in to a service waits, who reads Keeper records, and how many access changes are shown.' },
    sections: [
      { id: 'approval', title: { ko: '도구를 쓰기 전의 승인', en: 'Approvals before a tool runs' }, note: {
        ko: '사람이 승인할지 모델이 판단할지는 [승인 · 질문](#/work/inbox)의 「승인 방식」에서 고릅니다. 판단하는 모델은 [모델 화면](#/models?job=hitl_auto_judge)의 「도구 승인」에서 바꿉니다.',
        en: 'Whether a person or a model approves is chosen under Approval methods on [Approvals](#/work/inbox). The model that decides is Tool approval on the [Models screen](#/models?job=hitl_auto_judge).',
      }, holds: ['approval'] },
      { id: 'readers', title: { ko: 'Keeper 기록을 읽는 사람', en: 'Who reads Keeper records' }, holds: ['keeper_readers'] },
      { id: 'hidden', title: { ko: '대화와 도구 결과에서 가리는 것', en: 'What chat and tool results hide' }, holds: ['turn.redact_account_names'] },
      { id: 'one-password', title: { ko: '1Password에서 시크릿 읽기', en: 'Reading secrets from 1Password' }, holds: ['one_password'] },
      { id: 'service-login', title: { ko: 'Keeper가 쓸 서비스에 로그인', en: 'Signing in to services a Keeper uses' }, note: {
        ko: '로그인은 각 Keeper 설정의 「서비스」 탭에서 합니다.',
        en: 'Sign in on the Services tab in the settings of each Keeper.',
      }, holds: ['keeper_oauth.login_window_sec', 'keeper_oauth.request_timeout_sec'], closed: true },
      { id: 'changes', title: { ko: '접근 권한이 바뀐 기록', en: 'Changes to who may do what' }, holds: ['dashboard.access_change_ring_entries'], closed: true },
    ],
  },
  {
    id: 'memory',
    group: 'keepers',
    title: SETTINGS_PAGE_TITLES.memory,
    about: { ko: '일반 기억을 입력에 넣는 방법과 정리 시점, 스킬을 찾는 곳, Wiki 목록 표시를 정합니다.', en: 'Choose how Keepers receive and maintain ordinary memory, where they find Skills and whether they see the Wiki directory.' },
    sections: [
      { id: 'each-turn', title: { ko: '턴을 시작할 때 쓰는 기억', en: 'Memory at turn start' }, note: {
        ko: `[기억 화면](#${ROUTE.knowledgeMemory})에서 Keeper별 기록과 공유 기억을 확인합니다.`,
        en: `Open [Memory](#${ROUTE.knowledgeMemory}) to inspect individual Keeper records and shared memory.`,
      }, holds: ['memory_os.recall', 'memory_os.digest_max_bytes'] },
      { id: 'made', title: { ko: '기억 만들기', en: 'Making memories' }, holds: ['memory_os.librarian', 'memory_os.read_max_turns', 'memory_os.facts_max_bytes', 'memory_os'] },
      { id: 'skills', title: { ko: '스킬', en: 'Skills' }, note: {
        ko: '스킬마다 적힌 글은 [스킬](#/knowledge/skills)에서 읽고 고칩니다.',
        en: 'The text of each Skill is read and edited on [Skills](#/knowledge/skills).',
      }, holds: ['skills'] },
      { id: 'wiki', title: { ko: 'Wiki', en: 'Wiki' }, holds: ['wiki_contents'] },
    ],
  },
  {
    id: 'prompts',
    group: 'keepers',
    title: SETTINGS_PAGE_TITLES.prompts,
    about: { ko: '모든 Keeper와 내부 작업이 함께 받는 글입니다.', en: 'The text every Keeper and internal job receives.' },
    sections: [],
  },
  {
    id: 'presets',
    group: 'keepers',
    title: SETTINGS_PAGE_TITLES.presets,
    about: { ko: 'Keeper마다 쓰는 모델, 내부 작업의 모델, 지시문, 공유 프롬프트를 한 이름으로 저장해 두고 한 번에 되돌립니다.', en: 'Save the models of every Keeper and internal job, the instructions and the shared prompts under one name, and restore them at once.' },
    sections: [],
  },
  {
    id: 'system_one',
    group: 'keepers',
    title: SETTINGS_PAGE_TITLES.system_one,
    about: { ko: '모델 순서나 판정 서버를 지정한 용도에만 내용을 보냅니다. 공통 경로 없이 용도별로 정할 수 있습니다. 보드에 경로가 없으면 바로 정밀 판정합니다.', en: 'Only configured routes receive decisions. Each job can have its own route. Without one, the Board goes straight to full review.' },
    sections: [
      { id: 'service', title: { ko: '서비스', en: 'Service' }, holds: ['system_one.enabled', 'system_one.excluded_keepers'] },
      { id: 'questions', title: { ko: '맡기는 판단', en: 'What it decides' }, holds: ['system_one.board_attention', 'system_one.board_attention_confidence_floor', 'system_one'] },
      { id: 'servers', title: { ko: '모델 순서와 판정 서버', en: 'Model orders and decision servers' }, holds: ['system_one.order', 'system_one.destinations', 'system_one.routes'], closed: true },
    ],
  },
  {
    id: 'media',
    group: 'keepers',
    title: SETTINGS_PAGE_TITLES.media,
    about: { ko: '채팅에 올리는 파일과 Keeper가 만드는 파일, 이미지 읽기, 음성의 한도를 정합니다.', en: 'Set the limits of files put in a chat or made by a Keeper, of reading images, and of voice.' },
    sections: [
      { id: 'attachments', title: { ko: '받는 첨부 파일', en: 'Received attachments' }, holds: ['attachments'] },
      { id: 'made', title: { ko: 'Keeper가 만들거나 건네는 파일', en: 'Files a Keeper makes or hands over' }, holds: ['generated_media', 'peer_artifact'] },
      { id: 'vision', title: { ko: '이미지 읽기', en: 'Reading images' }, holds: ['vision.max_image_bytes', 'vision.max_dimension', 'vision.max_output_tokens', 'media_readers'] },
      { id: 'voice', title: { ko: '음성', en: 'Voice' }, holds: ['voice_bridge', 'voice'] },
      { id: 'ide', title: { ko: 'IDE에서 여는 파일', en: 'Files opened in the IDE' }, holds: ['operator.workspace_file_max_read_bytes'], closed: true },
      { id: 'vision-retry', title: { ko: '이미지를 읽지 못했을 때', en: 'When an image cannot be read' }, holds: ['vision'], closed: true },
    ],
  },
  {
    id: 'sandbox',
    group: 'keepers',
    title: SETTINGS_PAGE_TITLES.sandbox,
    about: { ko: 'Keeper가 일하는 실행 환경의 크기와 격리, 거기서 쓰는 도구의 한도를 정합니다.', en: 'Set the size and isolation of the environment a Keeper works in, and the limits of its tools.' },
    sections: [
      { id: 'microvm', title: { ko: 'microVM에서 일하는 Keeper', en: 'Keepers in a microVM' }, note: {
        ko: 'microVM은 Keeper마다 하나씩 띄우는 작은 가상 컴퓨터입니다. 크기는 모두 Keeper 하나의 몫입니다. microVM과 Docker 가운데 어디서 일할지는 그 Keeper의 설정에서 고릅니다.',
        en: 'A microVM is a small virtual computer, one for each Keeper, and every size here is for one Keeper. The settings of each Keeper choose between a microVM and Docker.',
      }, holds: ['sandbox.microvm_memory', 'sandbox.microvm_cpus', 'sandbox.microvm_work_volume_size', 'sandbox.microvm_build_volume_size', 'sandbox.microvm_dns', 'sandbox.microvm_connect_timeout_sec', 'sandbox.microvm_remove_timeout_sec'] },
      { id: 'firecracker', title: { ko: 'Mac의 Firecracker 워커', en: 'Firecracker worker on a Mac' }, note: {
        ko: 'Firecracker VM이 도는 Linux 한 대의 크기입니다. Linux가 1 GiB를 쓰고, VM 두 대가 나머지를 반씩 씁니다.',
        en: 'The size of the one Linux machine that runs the Firecracker VMs. Linux keeps 1 GiB, and two VMs split the rest.',
      }, holds: ['sandbox.firecracker_worker_memory'] },
      { id: 'container', title: { ko: 'Docker 컨테이너에서 일하는 Keeper', en: 'Keepers in a Docker container' }, note: {
        ko: '컨테이너 한 개에 적용할 기본값입니다. Keeper 설정에서 따로 정한 항목은 그 값을 씁니다.',
        en: 'These are defaults for each container. An individual Docker Keeper can override any of them.',
      }, holds: ['sandbox.memory', 'sandbox.tmpfs_size', 'sandbox.pids_limit', 'sandbox.nofile_limit'] },
      { id: 'documents', title: { ko: '문서 변환', en: 'Document conversion' }, note: {
        ko: '첨부한 문서를 페이지로 보여 주고, 산출물을 PDF·한글·엑셀 같은 파일로 내보내는 프로그램이 도는 곳입니다.',
        en: 'Where the program runs that shows attached documents as pages and exports work as PDF, HWP, Excel and other files.',
      }, holds: ['sandbox.document_renderer_runtime'] },
      { id: 'isolation', title: { ko: '격리와 시작', en: 'Isolation and starting' }, holds: ['sandbox.answer_timeout_sec', 'sandbox.preflight_enabled', 'sandbox.require_rootless', 'sandbox.require_userns', 'sandbox.seccomp_profile'] },
      { id: 'ssh', title: { ko: 'SSH 서버', en: 'SSH servers' }, holds: ['exec.ssh', 'exec.ssh.endpoints', 'sandbox.ssh_preflight_disk_free_min_kib', 'sandbox.ssh_preflight_ttl_sec', 'sandbox.ssh_preflight_read_ttl_sec'], closed: true },
      { id: 'cleanup', title: { ko: 'Keeper가 남긴 폴더 정리', en: 'Cleaning up what Keepers leave' }, holds: ['workspace_cleanup'], closed: true },
      { id: 'lsp', title: { ko: '언어 서버 (LSP)', en: 'Language servers (LSP)' }, holds: ['lsp', 'lsp.servers'], closed: true },
      { id: 'filter', title: { ko: '저장한 도구 결과 거르기', en: 'Filtering saved tool results' }, holds: ['result_filter'], closed: true },
      { id: 'tools', title: { ko: '도구와 프로그램', en: 'Tools and programs' }, holds: ['sandbox', 'official_clients', 'lane_addons', 'browser', 'machines'], closed: true },
    ],
  },
  {
    id: 'server',
    group: 'server',
    title: SETTINGS_PAGE_TITLES.server,
    about: { ko: '서버 주소와 인증서, 받아들이는 요청의 양, 밖의 서비스와 프로그램에 알리는 이름을 정합니다.', en: 'Set the server address, its certificate, how many requests it takes, and the names it gives outside services and programs.' },
    sections: [
      { id: 'address', title: { ko: '주소', en: 'Address' }, holds: ['transport.http_base_url', 'transport.host', 'transport.https_port', 'transport.tls_cert_file', 'transport.tls_key_file'] },
      { id: 'limits', title: { ko: '받아들이는 요청의 양', en: 'Requests it takes' }, note: {
        ko: '이보다 많이 오면 거절합니다. 요청 수가 0이면 모두 거절합니다.',
        en: 'Requests beyond these are refused. A count of 0 refuses them all.',
      }, holds: ['transport.rate_limit_per_sec', 'transport.rate_burst', 'transport.agent_rate_limit_per_sec', 'transport.agent_rate_burst', 'transport.max_body_bytes'] },
      { id: 'shutdown', title: { ko: '켜고 끄기', en: 'Start and stop' }, holds: ['bootstrap', 'shutdown'] },
      { id: 'sessions', title: { ko: 'MCP 세션', en: 'MCP sessions' }, holds: ['session', 'transport.list_page_size', 'transport.mcp_task_after_sec'], closed: true },
      { id: 'dashboard', title: { ko: '대시보드', en: 'Dashboard' }, holds: ['dashboard', 'operator', 'tui', 'transport.dev_mutation_origins'], closed: true },
      { id: 'oauth', title: { ko: '밖의 서비스와 프로그램에 알리는 이름과 주소', en: 'Names and addresses given to outside services and programs' }, holds: ['keeper_oauth', 'mcp_client', 'official_clients.client_name', 'official_clients.client_title'], closed: true },
      { id: 'resources', title: { ko: '서버가 쓰는 코어 · 메모리 · 열린 파일', en: 'Cores, memory and open files of the server' }, holds: ['operator.executor_domain_count', 'operator.gc_space_overhead', 'host_pressure'], closed: true },
      { id: 'connections', title: { ko: '연결과 버퍼', en: 'Connections and buffers' }, holds: ['transport'], closed: true },
    ],
  },
  {
    id: 'records',
    group: 'server',
    title: SETTINGS_PAGE_TITLES.records,
    about: { ko: '기록을 며칠 동안 두고 무엇을 로그에 남길지, 지표를 어디로 보낼지 정합니다.', en: 'Choose how long records are kept, what is logged, and where metrics are sent.' },
    sections: [
      { id: 'days', title: { ko: '보관하는 기간과 수', en: 'How long and how many' }, holds: ['maintenance.jsonl_retention_days', 'maintenance.runtime_manifest_retention_days', 'maintenance.terminal_schedule_retention_days', 'maintenance.task_archive_retention_days', 'maintenance.checkpoint_history_retained', 'maintenance.completion_review_retention_days', 'maintenance.webhook_retention_days', 'patch_walks.answer_retention_days'] },
      { id: 'wire', title: { ko: '모델과 주고받은 원문', en: 'Raw exchanges with models' }, holds: ['wire_capture'] },
      { id: 'log', title: { ko: '서버 로그', en: 'Server log' }, holds: ['debug', 'process_memory_log'] },
      { id: 'otel', title: { ko: '지표와 추적 보내기 (OpenTelemetry)', en: 'Sending metrics and traces (OpenTelemetry)' }, holds: ['otel'] },
      { id: 'board', title: { ko: 'Board 저장', en: 'Writing the Board' }, holds: ['board'], closed: true },
      { id: 'size', title: { ko: '기록 파일을 쓰고 정리하기', en: 'Writing and cleaning up record files' }, holds: ['metrics', 'heartbeat.stage_timing_ring_size', 'maintenance'], closed: true },
    ],
  },
  {
    id: 'workflow',
    title: SETTINGS_PAGE_TITLES.workflow,
    about: { ko: '패치베이 배선, 반복 예약의 시각과 전달 방식, 구독, Add-on과 출력별 모델, 그룹, Keeper를 한 파일에서 비교하고 저장합니다.', en: 'Compare and apply patch cables, repeat rules, wake routes, subscriptions, add-ons, output models, groups and Keepers in one file.' },
    sections: [],
  },
  {
    id: 'file',
    title: SETTINGS_PAGE_TITLES.file,
    about: { ko: 'runtime.toml을 직접 고칩니다.', en: 'Edit runtime.toml itself.' },
    sections: [],
  },
  {
    id: 'answers',
    group: 'elsewhere',
    path: ROUTE.modelAnswers,
    title: SETTINGS_PAGE_TITLES.answers,
    about: { ko: '모델이 답하는 방식과 답을 기다리는 시간을 정합니다. 답이 멈췄을 때 다시 부를 시점도 정합니다.', en: 'Set how models answer Keepers, how long to wait, and when to call again after a stall.' },
    sections: [
      { id: 'answers', title: { ko: '답의 성격', en: 'What answers are like' }, note: {
        ko: '모든 Keeper에 적용됩니다. 어떤 모델을 부를지는 [모델 순서](#/models)에서 정합니다.',
        en: 'Applies to every Keeper. The [model orders](#/models) set which model is called.',
      }, holds: ['turn.enable_thinking', 'turn.temperature'] },
      { id: 'waits', title: { ko: '답을 기다리는 시간', en: 'How long to wait for an answer' }, holds: ['turn.first_event_timeout_sec', 'turn.stream_idle_timeout_sec', 'turn.provider_call_deadline_sec', 'heartbeat.body_timeout_sec', 'official_clients.admission_timeout_sec'] },
      { id: 'stalled', title: { ko: '모델이 답하다 멈추거나 한도에 걸렸을 때', en: 'When a model stalls or hits a limit' }, holds: ['turn.stall_retry_max', 'turn.stall_retry_interval_sec', 'heartbeat.rate_limit_backoff_cap_sec', 'heartbeat.resting_usage_read_interval_sec'] },
    ],
  },
] as const satisfies readonly SettingsPageSpec[]

/** Screens of other menus that people look for in the settings. The front page lists them after its own pages, and a
 *  search finds them. The settings draw none of them. */
export const SCREENS_OF_OTHER_MENUS = [
  {
    id: 'model-orders',
    path: ROUTE.models,
    title: NAV_SUBTAB_COPY.models,
    about: {
      ko: 'Keeper와 내부 작업이 어떤 모델을 어떤 순서로 부를지, 어떤 AI 회사 계정을 함께 쓸지 정합니다.',
      en: 'Set which models Keepers and internal jobs call, in what order, and the AI company accounts they share.',
    },
  },
  {
    id: 'addons',
    path: ROUTE.lanesAddons,
    title: NAV_SUBTAB_COPY.addons,
    about: {
      ko: 'Keeper가 웹 브라우저, 카메라, 음악 같은 것을 다루게 하는 추가 기능을 설치합니다.',
      en: 'Install what lets Keepers use a web browser, a camera, music and more.',
    },
  },
] as const satisfies readonly Required<Pick<SettingsPageSpec, 'id' | 'path' | 'title' | 'about'>>[]

export function settingsSectionTitle(page: SettingsPageId, section: string): BilingualCopy {
  return SETTINGS_PAGES.find((spec) => spec.id === page)!.sections.find((spec) => spec.id === section)!.title
}

/** The page a settings address opens; undefined is the home. */
export function settingsPageOf(route: Pick<ResolvedRoute, 'subroute' | 'query'>): (typeof SETTINGS_PAGES)[number] | undefined {
  const id = settingsPageIdOf(route)
  return id === undefined ? undefined : SETTINGS_PAGES.find((page) => page.id === id)
}

/** Values the connection cards set. */
export const EDITED_ON_CONNECTION_CARDS: ReadonlySet<string> = new Set([
  'slack.enabled', 'slack.trigger_policy', 'discord.enabled', 'discord.trigger_policy', 'telegram.enabled',
  'imessage.enabled', 'imessage.reply_mode', 'imessage.poll_interval_sec', 'imessage.chat_db_path',
  'imessage.self_chat_guid', 'imessage.cursor_path',
])

/** Holds one table for each Keeper with the hosts it may reach, which the settings of that Keeper edit. */
export const KEEPER_HOSTS_TABLE = 'egress.keepers'

/** The page a table goes to when no section names it, by the server's category. */
export const PAGE_OF_SERVER_CATEGORY: Readonly<Record<string, SettingsPageId>> = {
  runtime_providers: 'connectors',
  economy_connectors: 'connectors',
  routing_failover: 'answers',
  keepers_autonomy: 'keepers',
  memory_knowledge: 'memory',
  sandbox_infra: 'sandbox',
  observability_ops: 'records',
}
