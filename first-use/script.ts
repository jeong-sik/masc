// What the Keepers of the walk do. They have no mind: these calls lie here, and
// the stand-in for their model makes one after the other.
import { readFileSync } from 'node:fs'
import { join } from 'node:path'

export const KEEPER = 'grida', DESIGN = 'day-bread'
/** Those whom the patch is to wake: one of the first group for each choice, all of the second for a release. */
export const MAKERS: readonly string[] = ['maker-one', 'maker-two'], MOVER = 'mover'
export const DESIGN_TOOLS = ['design_draw', 'design_edit', 'design_read', 'design_look', 'design_show', 'design_release']

const file = (name: string) => readFileSync(join(import.meta.dirname, 'design', name), 'utf8')

/** Word for word what docs/guides/design-studio.md tells a person to say. */
export const ASK = '동네 빵집의 첫 화면을 그려 줘. 하루에 두 번 굽고, 오후 네 시면 다 팔려. 서로 다른 시안 세 개를 내서 내가 고르게 해 줘.'
/** What the person writes on the board, beside the pick. By it the stand-in knows the answer when it comes. */
export const REASON = '네 시에 끝난다는 말이 멀리서도 보여서 좋아요'
export const AT_A_PLACE = '이 줄은 두 배로 크게 해 주세요'
/** What the person writes when the draft that was taken is to change, and what stands beside the second pick. */
export const CHANGE = '아래 두 줄도 멀리서 읽히게 키워 주세요', SEND_OUT = '이걸로 내보내 주세요'
/** What the person asks for afterwards, with other settings for approvals. */
export const FREELY = '제목을 조금 더 작게 해 줘', BY_HAND = '제목을 다시 조금만 키워 줘'
/** What two Keepers are asked for at the same moment. */
export const RAIN = '비 오는 날에 붙일 쪽지도 한 장 그려 줘', LEAFLET = '나눠 줄 전단을 한 장 그려 줘', LEAFLETS = 'bread-leaflet'
/** What is asked for while there is no browser, and again when there is one. */
export const DARKER = '쪽지 바탕을 조금 더 어둡게 해 줘', AGAIN = '아까 그림이 없던 시안을 다시 보여 줘'
/** The last question. The server is ended while it waits. */
export const ONCE_MORE = '제목이 큰 것과 작은 것 가운데 고르게 해 줘', AFTER_ALL = '서버를 껐다 켠 뒤에 답합니다'
/** What a cable of the patch says to a Keeper. */
export const RINGS = { picks: 'Add-on output picks was updated', releases: 'Add-on output releases was updated' } as const

/** What a Keeper with a mind would go by. */
export interface Known {
  /** What the earlier calls of the scene were told, in their order. */
  readonly answers: readonly string[]
  /** The message with which the scene began. */
  readonly words: string
}
export interface Step { readonly tool: string; readonly args: object | ((known: Known) => object) }
export interface Scene {
  readonly name: string
  /** Whose it is, when it is not the one of the Keeper that draws. */
  readonly who?: readonly string[]
  /** Its first drawing waits until all such scenes are about to draw. */
  readonly together?: true
  /** A cable begins it, and it is gone through again each time. */
  readonly often?: true
  /** What the message holds with which it begins. */
  readonly starts: string
  readonly steps: readonly Step[]
  /** The last word of the Keeper. */
  readonly says: string
}

const draft = (n: number) => `${DESIGN}/${n}`
/** The first draft that a text names. The answer to a call that made one begins with it, and so does what a person chose. */
export const namedIn = (text = ''): number => Number(new RegExp(`${DESIGN}/(\\d+)`).exec(text)?.[1] ?? 0)
/** The newest release that a text names. */
const versionIn = (text = ''): string => new RegExp(`${DESIGN}@[\\d.]*\\d`).exec(text)?.[0] ?? DESIGN

/** Three drafts that are built in three ways: a day as a line from top to bottom, a shelf that empties, one sentence. */
const DRAWS: readonly Step[] = [
  { tool: 'design_draw', args: {
    design: DESIGN, brief: ASK, page: file('line.html'), foundation: file('line.txt'),
    parts: { 'bake-row': file('bake-row.html') }, note: '하루를 위에서 아래로 세웠습니다',
  } },
  { tool: 'design_draw', args: { design: DESIGN, page: file('shelf.html'), foundation: file('shelf.txt'), note: '진열대가 비어 가는 모습입니다' } },
  { tool: 'design_draw', args: { design: DESIGN, page: file('door.html'), foundation: file('door.txt'), note: '문에 붙이는 한 문장입니다' } },
]

export const SCENES: readonly Scene[] = [
  { name: 'ask', starts: ASK, says: '시안 세 개를 보드에 올렸습니다. 고르시면 이어서 고치겠습니다.', steps: [
    ...DRAWS,
    { tool: 'design_read', args: { of: draft(1), what: 'report' } },
    // The first draft is drawn with a note that is too small, as a model does it. This mends it.
    { tool: 'design_edit', args: { draft: draft(1), foundation: 'note.size = text.size * 0.9', note: '작은 글씨를 키웠습니다' } },
    { tool: 'design_show', args: { design: DESIGN, drafts: [2, 3, 4], question: '세 시안 가운데 어느 것이 가게 앞에 서 있는 느낌인가요?' } },
  ] },
  { name: 'pick', starts: REASON, says: '고르신 시안에서 말씀하신 자리를 고쳤습니다.', steps: [
    { tool: 'design_read', args: { of: DESIGN, what: 'answers' } },
    { tool: 'design_read', args: { of: DESIGN, what: 'pins' } },
    { tool: 'design_edit', args: { draft: draft(3), foundation: 'head.size = text.size * 1.8', note: '남기신 말대로 키웠습니다' } },
  ] },
  { name: 'revise', starts: CHANGE, says: '고친 시안을 앞의 것과 나란히 올렸습니다.', steps: [
    { tool: 'design_edit', args: { draft: draft(3), foundation: 'head.size = text.size * 2.2', note: '아래 두 줄을 키웠습니다' } },
    { tool: 'design_show', args: ({ answers }) => ({ design: DESIGN, drafts: [3, namedIn(answers[0])], question: '고친 쪽이 길 건너에서도 읽히나요?' }) },
  ] },
  { name: 'release', starts: SEND_OUT, says: '내보냈습니다. 보드에서 내려받을 수 있습니다.', steps: [
    { tool: 'design_release', args: ({ words }) => ({ draft: draft(namedIn(words)), note: '첫 판입니다' }) },
  ] },
  // What the groups of the patch are told to do when it wakes them: config/patch-templates/preset-design-studio/groups.
  { name: 'build', who: MAKERS, often: true, starts: RINGS.picks, says: '고르신 시안을 맡고 파일을 받았습니다.', steps: [
    { tool: 'design_read', args: {} },
    { tool: 'keeper_tasks_list', args: { query: `화면: ${DESIGN}/`, include_done: true } },
    { tool: 'keeper_task_create', args: ({ answers }) => ({ title: `화면: ${draft(namedIn(answers[0]))}`, description: '사람이 고른 시안을 동네 빵집 저장소의 화면으로 만든다.' }) },
    { tool: 'design_release', args: ({ answers }) => ({ draft: draft(namedIn(answers[0])) }) },
  ] },
  { name: 'move', who: [MOVER], often: true, starts: RINGS.releases, says: '새 판에 무엇이 들어 있는지 읽었습니다.', steps: [
    { tool: 'design_read', args: { of: DESIGN, what: 'releases' } },
    { tool: 'design_read', args: ({ answers }) => ({ of: versionIn(answers[0]) }) },
  ] },
  { name: 'freely', starts: FREELY, says: '제목을 줄였습니다.', steps: [
    { tool: 'design_edit', args: { draft: draft(3), foundation: 'title.size = text.size * (4..9)', note: '제목을 줄였습니다' } },
  ] },
  { name: 'by-hand', starts: BY_HAND, says: '제목을 키웠습니다.', steps: [
    { tool: 'design_edit', args: { draft: draft(3), foundation: 'title.size = text.size * (4.5..10)', note: '제목을 조금 키웠습니다' } },
  ] },
  { name: 'rain', starts: RAIN, together: true, says: '비 오는 날 쪽지를 그렸습니다.', steps: [
    { tool: 'design_draw', args: { design: DESIGN, page: file('door.html').replace('네 시면 다 팔려요', '비가 와도 네 시면 다 팔려요'), foundation: draft(3), note: '비 오는 날 쪽지입니다' } },
  ] },
  { name: 'leaflet', who: [MOVER], starts: LEAFLET, together: true, says: '전단을 그렸습니다.', steps: [
    { tool: 'design_draw', args: { design: LEAFLETS, brief: LEAFLET, page: file('shelf.html'), foundation: file('shelf.txt').replace('oklch(0.72 0.13 70)', 'oklch(0.7 0.14 40)'), note: '나눠 줄 전단입니다' } },
  ] },
  { name: 'darker', starts: DARKER, says: '시안은 남겼고, 그림은 아직 없습니다.', steps: [
    { tool: 'design_edit', args: { draft: draft(3), foundation: 'paper = oklch(0.36 0.09 150)', note: '바탕을 어둡게 했습니다' } },
  ] },
  { name: 'again', starts: AGAIN, says: '그림이 생겼습니다.', steps: [
    { tool: 'design_look', args: ({ words }) => ({ of: [draft(namedIn(words))] }) },
  ] },
  { name: 'once-more', starts: ONCE_MORE, says: '두 시안을 올렸습니다.', steps: [
    { tool: 'design_show', args: { design: DESIGN, drafts: [2, 3], question: '제목은 어느 쪽 크기가 좋은가요?' } },
  ] },
  { name: 'after-all', starts: AFTER_ALL, says: '말씀대로 하겠습니다.', steps: [
    { tool: 'design_read', args: { of: DESIGN, what: 'answers' } },
  ] },
]
