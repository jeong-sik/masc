/**
 * What the shared prompts are called in Korean, grouped by what they are for.
 *
 * The server names a prompt by its key. A prompt this list leaves out, and every
 * prompt on the English screen, keeps the key and the server's description, and
 * stands under the server's category.
 */

import { currentUiLang, resolveCopy, type BilingualCopy, type UiLang } from '../../lib/copy'
import { PROMPT_USED_FROM } from '../keepers/keeper-config-copy'
import type { PromptOperatorSurface } from '../../__generated__/PromptsTabPrompt_prompt.graphql'

interface PromptGroupSpec {
  readonly title: BilingualCopy
  /** From when a saved text is used, where every prompt of the group has the same answer. */
  readonly usedFrom?: string
  /** Key, name, and what the text decides. */
  readonly prompts: readonly (readonly [key: string, name: string, about: string])[]
}

const GROUPS: readonly PromptGroupSpec[] = [
  {
    title: { ko: '모든 Keeper가 받는 글', en: 'Every Keeper' },
    usedFrom: PROMPT_USED_FROM,
    prompts: [
      ['keeper', 'Keeper 공통 지침', '도구를 쓰는 방법과 일을 이어 가는 방법을 적습니다.'],
      ['keeper.worldview', '이 세계의 가치관', '무엇을 잘한 일로 치는지 적습니다. 비워 두어도 됩니다.'],
      ['keeper.identity', '자기 이름 알려 주기', 'Keeper에게 자기가 누구인지 알려 줍니다.'],
      ['keeper.workspace', '작업 공간 안내', '작업 폴더와 경로를 쓰는 방법을 알려 줍니다.'],
    ],
  },
  {
    title: { ko: '때에 따라 받는 글', en: 'Some turns' },
    prompts: [
      ['keeper.codex.native_read', 'Codex로 일할 때', 'Codex의 도구로는 읽기만 하는 Keeper에게, 파일은 MASC의 Write와 Edit로 고치라고 알려 줍니다.'],
      ['keeper.antigravity.native_none', 'Antigravity로 일할 때', '내장 도구를 끈 Keeper가 MASC 도구를 쓰게 합니다.'],
      ['keeper.official_client.resume', '끊긴 일을 이어 할 때', '이미 끝낸 것은 되풀이하지 않고 남은 일만 하게 합니다.'],
      ['keeper.fork', '일을 잠시 나누어 맡을 때', '나누어 맡은 한 가지만 하고 결과를 돌려주게 합니다.'],
      ['keeper.fork.channel', '바쁠 때 온 메신저 글', '다른 일을 하는 동안 온 글에 바로 답할지, 나중으로 넘길지 정합니다.'],
      ['keeper.fork.panel', '방송 패널로 받은 질문', '라디오에서 온 질문에 답할지 정하고 답을 씁니다.'],
    ],
  },
  {
    title: { ko: '기억', en: 'Memory' },
    prompts: [
      ['librarian.ask', '턴에서 기억 뽑기', 'Librarian이 대화에서 무엇을 기억으로 남길지 정합니다. 고치면 서버를 다시 켠 뒤부터 씁니다.'],
      ['librarian.working_context', '밀린 입력 묶기', 'Librarian이 아직 처리하지 않은 입력을 상황별로 묶습니다.'],
      ['keeper.memory.selection', '지금 일에 맞는 기억 고르기', 'Keeper의 기억과 공유 기억에서 지금 일에 쓸 것을 고르는 기준입니다.'],
      ['keeper.memory.selection.candidate', '기억 하나씩 묻기', '고를 기억을 하나씩 물을 때 붙는 줄입니다.'],
      ['workspace_memory_search', '공유 기억 검색어 고르기', '다른 Keeper가 같은 일을 다르게 표현했을 때 쓸 검색어와 검색어별 조회 건수를 정합니다.'],
      ['workspace_memory_curator', '공유 기억 정리', '여러 Keeper의 기억에서 같은 것과 어긋나는 것을 가려냅니다.'],
    ],
  },
  {
    title: { ko: '판정', en: 'Judgements' },
    prompts: [
      ['judge.effect', '승인 요청 판정', 'Keeper가 밖에 하려는 일을 허락할지, 막을지, 사람에게 물을지 정합니다.'],
      ['judge.effect.results', '승인 판정: 도구가 돌려준 글 읽기', '심판에게 도구가 돌려준 글도 보낼 때, 그 글을 어떻게 읽을지 알려 줍니다.'],
      ['judge.effect.results_unseen', '승인 판정: 도구가 돌려준 글이 없을 때', '심판에게 도구가 돌려준 글을 보내지 않을 때, 없다고 알려 줍니다.'],
      ['judge.effect.read_text', '승인 판정: 남의 글을 읽은 턴', '남의 글을 읽은 턴의 요청을 판정할 때, 그 글과 도구의 설명을 어디서 볼지 알려 줍니다. 도구가 돌려준 글도 보낼 때 씁니다.'],
      ['judge.effect.read_text_unseen', '승인 판정: 읽은 글이 없을 때', '남의 글을 읽은 턴의 요청을 판정할 때, 그 글을 보내지 않으면 없다고 알려 줍니다.'],
      ['judge.board', '새 글을 볼 Keeper 판정', 'Board에 올라온 글이 그 Keeper에게 관련 있는지 정합니다.'],
      ['judge.tool_call', '패치 심판의 도구 호출 판정', '패치가 고른 도구 호출을 실행할지, 막을지, 사람에게 물을지 정합니다. 기준은 패치에 적습니다.'],
      ['judge.tool_call.results', '패치 심판: 앞서 끝난 호출과 돌려준 글', '심판에게 도구가 돌려준 글도 보낼 때, 앞서 끝난 호출을 어떻게 읽을지 알려 줍니다.'],
      ['judge.tool_call.results_unseen', '패치 심판: 앞서 끝난 호출', '심판에게 도구가 돌려준 글을 보내지 않을 때, 앞서 끝난 호출을 어떻게 읽을지 알려 줍니다.'],
      ['judge.input_speaker', '보낸 사람 표시의 뜻', '승인 요청과 도구 호출을 판정할 때, 메시지를 누가 보냈는지 적은 표시를 어떻게 읽을지 알려 줍니다.'],
      ['judge.destination', '글이 가는 곳의 뜻', '승인 요청과 도구 호출을 판정할 때, 그 글이 어디로 가고 누가 볼 수 있는지 적은 것을 어떻게 읽을지 알려 줍니다. 심판에게 곳을 알려 주지 않는 호출에는 쓰지 않습니다.'],
      ['judge.keeper_instructions', 'Keeper 지시문의 뜻', '승인 요청을 판정할 때, Keeper에게 적어 준 지시문을 어떻게 읽을지 알려 줍니다. 심판에게 지시문을 보여 주지 못한 요청에는 쓰지 않습니다.'],
      ['verification', 'Task 완료 확인', 'Task가 정말 끝났는지 증거와 견줍니다.'],
      ['goal_criterion_review.criterion', 'Goal 성공 조건 심사', '성공 조건이 구체적이고 이룰 수 있는지 봅니다.'],
      ['goal_verification.proof', 'Goal 달성 확인', '잰 값이 목표에 닿았는지 봅니다.'],
    ],
  },
  {
    title: { ko: '이미지', en: 'Images' },
    prompts: [
      ['keeper.vision.extraction_query', '받은 이미지를 글로 옮기기', '첨부 이미지를 처음 받았을 때 무엇을 옮겨 적을지 정합니다.'],
      ['keeper.vision.request_header', '이미지를 읽어 달라는 말의 첫 줄', '이미지를 글로 옮길 때와 이미지에 대해 물을 때 맨 앞에 붙습니다.'],
      ['keeper.vision.output', '이미지 출력 형식', '이미지를 읽은 결과를 어떤 형식으로 돌려줄지 정합니다.'],
      ['keeper.postcard.memory', '기억 엽서', '기억 한 장면을 엽서 그림으로 그리는 방법입니다.'],
      ['keeper.postcard.visit', '방문 그림', 'Keeper가 찾아간 장면을 그리는 방법입니다.'],
      ['keeper.postcard.subject', '그림 속 Keeper의 모습', '엽서와 방문 그림에 그릴 Keeper의 생김새입니다.'],
    ],
  },
  {
    title: { ko: 'Patchbay 패널 공통 서식', en: 'Shared Patchbay panel templates' },
    usedFrom: '심판을 부를 때 모든 패치가 함께 쓰는 서식입니다. 자리별 지시문은 Patchbay의 「패널과 심판」에서 바꿉니다.',
    prompts: [
      ['fusion.judge', '질문과 패널 답', '심판에게 질문과 패널 답을 어떻게 보여 줄지 정합니다.'],
      ['fusion.judge.meta', '앞선 심판들의 판단', '앞선 심판의 판단을 다음 심판에게 전달할 때 씁니다.'],
      ['fusion.judge.output', '판단 기준과 응답 형식', '심판이 근거를 살피는 기준과 JSON으로 답하는 방법을 정합니다.'],
    ],
  },
  {
    title: { ko: 'Candle', en: 'Candle' },
    prompts: [
      ['candle_appraiser_grade', 'Goal의 등급 매기기', 'Goal이 얼마나 큰 일인지 정합니다.'],
      ['candle_appraiser_relation', 'Goal에 도움이 된 Task 고르기', 'Task 하나가 Goal에 보탬이 되는지 봅니다.'],
      ['candle_appraiser_weights', 'Keeper마다 몫 나누기', '함께 일한 Keeper들의 몫을 나눕니다.'],
    ],
  },
  {
    title: { ko: '밖에서 접속하는 에이전트', en: 'Agents that connect from outside' },
    prompts: [
      ['mcp.full', 'MCP로 접속한 에이전트', 'MASC의 MCP에 붙은 에이전트가 처음 받는 안내입니다.'],
      ['mcp.managed_agent', '관리형 에이전트', 'managed-agent 주소로 붙은 에이전트가 처음 받는 안내입니다.'],
      ['mcp.operator_remote', '원격 운영자', '운영자 도구만 여는 주소로 붙었을 때 받는 안내입니다.'],
      ['mcp.seat', '초대받은 참가자', '함께 쓰는 DOS 기계에 초대받은 에이전트가 받는 안내입니다.'],
      ['play.agent_guide', 'DOS 기계 초대 링크 설명서', '초대 링크를 받은 에이전트가 읽는 설명서입니다.'],
    ],
  },
  {
    title: { ko: '연결 점검', en: 'Connection checks' },
    prompts: [
      ['runtime_verification.challenge', '모델 연결 점검', '모델이 도구를 부르고 답을 돌려주는지 볼 때 보냅니다.'],
    ],
  },
]

/** The keys this list names. */
const NAMED_PROMPT_KEYS: readonly string[] = GROUPS.flatMap((group) => group.prompts.map(([key]) => key))

const PLACES: ReadonlyMap<string, { readonly group: PromptGroupSpec; readonly name: string; readonly about: string }> = new Map(
  GROUPS.flatMap((group) => group.prompts.map(([key, name, about]) => [key, { group, name, about }] as const)),
)

const ORDER: ReadonlyMap<string, number> = new Map(NAMED_PROMPT_KEYS.map((key, index) => [key, index]))

const PIECES: BilingualCopy = { ko: '조각', en: 'Pieces' }

/** What the server says of a prompt that decides where it stands and what it is called. */
interface PromptToName {
  readonly key: string
  readonly category: string
  readonly description: string
  readonly operatorSurface: PromptOperatorSurface
}

function placeInList(entry: PromptToName): number {
  return ORDER.get(entry.key) ?? (entry.operatorSurface === 'FRAGMENT' ? ORDER.size + 1 : ORDER.size)
}

function groupTitle(entry: PromptToName, lang: UiLang): string {
  const place = PLACES.get(entry.key)
  if (place) return resolveCopy(place.group.title, lang)
  return entry.operatorSurface === 'FRAGMENT' ? `${resolveCopy(PIECES, lang)} · ${entry.category}` : entry.category
}

export interface PromptWords {
  /** Undefined where the key is the only name. */
  readonly name: string | undefined
  readonly about: string
  readonly usedFrom: string | undefined
}

export interface NamedPrompt<P> extends PromptWords {
  readonly entry: P
}

export interface PromptGroup<P> {
  readonly title: string
  readonly prompts: readonly NamedPrompt<P>[]
}

/** The name of a prompt, or its key where it has none. */
export function promptName(key: string, lang: UiLang = currentUiLang()): string {
  return (lang === 'ko' ? PLACES.get(key)?.name : undefined) ?? key
}

export function promptWords(prompt: Pick<PromptToName, 'key' | 'description'>, lang: UiLang): PromptWords {
  const place = lang === 'ko' ? PLACES.get(prompt.key) : undefined
  return { name: place?.name, about: place?.about ?? prompt.description, usedFrom: place?.group.usedFrom }
}

/** The prompts under the group of each, in the order of this list. What it leaves out follows, by the server's category. */
export function groupPrompts<P extends PromptToName>(entries: readonly P[], lang: UiLang): readonly PromptGroup<P>[] {
  const groups = new Map<string, NamedPrompt<P>[]>()
  for (const entry of [...entries].sort((a, b) => placeInList(a) - placeInList(b))) {
    const title = groupTitle(entry, lang)
    groups.set(title, [...(groups.get(title) ?? []), { entry, ...promptWords(entry, lang) }])
  }
  return [...groups].map(([title, prompts]) => ({ title, prompts }))
}
