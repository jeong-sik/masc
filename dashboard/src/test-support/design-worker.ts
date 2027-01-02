import type {
  Answer, Card, Code, Draft, ElementSources, Facet, MeasuredElement, Piece, Pin, ProjectPage, Release, ReleasedFile, Round, Shot,
  SourceSnapshot, Start, Unread,
} from '../workspaces/design-board/design-answers'
import { isRecord } from '../lib/type-guards'
import { readFlowFile, type FlowFile } from '../workspaces/design-board/design-flow'
import type { Acts, Readings } from '../workspaces/design-board/design-line'
import { laneAddonsRelayData } from './lane-addons-graphql'

/** A design as the stand-in keeps it. Drafts are newest first, as the worker lists them. */
export interface KeptDesign {
  readonly design: string
  project?: string
  readonly wears?: string
  readonly brief: string
  readonly owner: string
  readonly frames: readonly string[]
  drafts: readonly Draft[]
  rounds: readonly Round[]
  pins?: readonly Pin[]
  releases?: readonly Release[]
  readers?: readonly string[]
}

export interface KeptFile {
  readonly type: string
  readonly bytes: Uint8Array
  readonly entries?: readonly ReleasedFile[]
  /** How to begin with them. A release that went out before that was written down does not say. */
  readonly begin?: readonly Start[]
}

/** Words of a question that the host shows, by facet. */
const FACET_LABELS: Readonly<Record<Facet, string>> = {
  colour: '색', type: '글자체', scale: '글자 크기', space: '여백', shape: '모양', motion: '움직임',
}

export const aDraft = (n: number, shots: readonly Shot[], more: Partial<Draft> = {}): Draft => ({
  n, from: null, took: {}, wears: null, note: '', who: 'bakery', at: 1_798_000_000, state: 'drawn', shots,
  faults: 0, report: [], promises: [], ...more,
})

export const aRound = (design: string, round: number, shown: Round['shown'], order: readonly number[], more: Partial<Round> = {}): Round => ({
  design, round, ask: `${design}:${round}`, question: '어느 쪽이 가게 앞 같으세요?',
  decides: { what: 'look', say: '모습을 골라 주세요. 색과 글자, 모양을 보면 됩니다.' }, because: null,
  order, differ: ['colour', 'type'], shown, who: 'bakery', at: 1_798_000_000, answer: null, withdrawn: null, ...more,
})

class Refused extends Error {
  readonly code: 'missing' | 'refused'
  constructor(message: string, code: 'missing' | 'refused' = 'refused') {
    super(message)
    this.code = code
  }
}

const text = (value: string, hint?: string) => ({ free_text: hint === undefined ? {} : { hint }, prompt: value })
const choice = (choice_id: string, label: string) => ({ choice_id, label, description: null })

/** The questions that the worker lists for a round (`design_show`), as `GET /api/v1/lane-addons/asks` has them. */
function questionsOf({ design, order, differ, question }: Round) {
  const single = order.length === 1
  return [
    {
      question_id: 'which', header: '디자인 고르기', mode: 'single', ...text(question, '말로 답해도 됩니다'),
      choices: single
        ? [choice(`${design}/${order[0]}`, '이대로 좋습니다'), choice('none', '다시 그려 주세요')]
        : [
          ...order.map((draft, index) => choice(`${design}/${draft}`, `${index + 1}번`)),
          choice('alike', '비슷합니다'), choice('none', '다 별로입니다'),
        ],
    },
    ...(single || differ.length === 0 ? [] : [{
      question_id: 'why', header: '까닭', mode: 'multi', ...text('무엇 때문인가요? 안 골라도 됩니다.'),
      choices: differ.map(facet => choice(facet, FACET_LABELS[facet])),
    }]),
    { question_id: 'words', header: '하고 싶은 말', mode: 'single', ...text('더 하고 싶은 말이 있으면 적어 주세요.', '제목은 조금 더 작게요'), choices: [] },
  ]
}

interface Submission {
  readonly question_id: string
  readonly response: { readonly kind: string; readonly choice_ids?: readonly string[]; readonly text?: string }
}

/** What the worker writes down for the answers that the host kept. */
function answerOf(round: Round, answers: readonly Submission[], at: number): Answer {
  const said = (id: string) => answers.find(answer => answer.question_id === id)?.response
  const which = said('which')
  const chosen = which?.choice_ids?.[0]
  const rest = {
    because: (said('why')?.choice_ids ?? []) as readonly Facet[],
    words: [which?.text, said('words')?.text].filter(Boolean).join('\n'), who: 'operator', at,
  }
  if (chosen === undefined) return { answer: 'words', ...rest }
  return chosen === 'alike' || chosen === 'none' ? { answer: chosen, ...rest }
    : { answer: 'this', draft: Number(chosen.slice(round.design.length + 1)), ...rest }
}

const base64 = (bytes: Uint8Array) => btoa(Array.from(bytes, byte => String.fromCharCode(byte)).join(''))
export const sha256 = async (bytes: Uint8Array) =>
  Array.from(new Uint8Array(await crypto.subtle.digest('SHA-256', new Uint8Array(bytes))), byte => byte.toString(16).padStart(2, '0')).join('')

/** What a test may take over: an answer of its own instead of the stand-in's, or a wait before it. */
export type Between = (path: string, body: Record<string, unknown>) => Promise<Response | undefined> | undefined

/**
 * A server with one design studio, installed as `installation`, whose worker keeps these designs in memory: section 5 of
 * the contract between the board and the worker. `calls` lists what the worker was asked and `answers` what the host was
 * told, oldest first.
 */
export function designStudio({
  designs, files = new Map(), installation = 'design-studio', piece = 48 * 1024, between = () => undefined, pinTarget,
  pack = () => undefined, boxes = new Map(), shared = () => ({ foundations: [], parts: [] }),
}: {
  readonly designs: readonly KeptDesign[]
  readonly files?: ReadonlyMap<string, KeptFile>
  readonly installation?: string
  /** The most bytes of a file in one answer. */
  readonly piece?: number
  between?: Between
  pinTarget?: (shot: Shot, x: number, y: number) => Pick<Pin, 'mark' | 'on'>
  /** The tar that the studio makes of a draft, which is one of the files. It is still packing while there is none. */
  pack?: (design: KeptDesign, draft: number) => string | undefined
  /** What was measured in a picture, by the SHA-256 of its bytes. */
  readonly boxes?: ReadonlyMap<string, readonly MeasuredElement[]>
  /** What these designs of one project have in common. The studio reads that off their drafts. */
  shared?: (designs: readonly string[]) => Pick<ProjectPage, 'foundations' | 'parts'>
}) {
  const calls: Readonly<Record<string, unknown>>[] = []
  const sources = new Map<string, SourceSnapshot>()
  const flows: FlowFile[] = []
  let revision = 0
  const answers: { readonly ask_id: string; readonly answers: readonly Submission[] }[] = []
  /** What the host kept and the worker has not read yet. */
  const kept = new Map<string, readonly Submission[]>()
  let started = 1
  let state: 'running' | 'starting' | 'gone' = 'running'
  let called = true
  let lastPin = 0

  const rounds = () => designs.flatMap(one => one.rounds)
  const open = (round: Round) => round.answer === null && round.withdrawn === null
  const cardOf = ({ design, project, wears, brief, owner, drafts, releases = [] }: KeptDesign): Card => ({
    design, project, wears, brief, owner, drafts: drafts.length, last: drafts[0]!,
    release: releases[0]?.version ?? null, at: drafts[0]!.at,
  })
  /** The worker reads what the host kept for it. */
  function hear() {
    for (const one of designs) {
      one.rounds = one.rounds.map(round => {
        const said = kept.get(round.ask)
        return said && open(round) ? { ...round, answer: answerOf(round, said, Date.now() / 1000) } : round
      })
    }
  }

  const inProject = (name: unknown) => designs.filter(({ project }) => project === name)
  const inside = ({ owner, readers = [] }: KeptDesign) => [owner, ...readers]
  /** The Keepers that come into every one of these. */
  const inAll = (some: readonly KeptDesign[]) =>
    [...new Set(some.flatMap(inside))].filter(keeper => some.every(one => inside(one).includes(keeper))).sort()

  function designOf(name: unknown): KeptDesign {
    const one = designs.find(({ design }) => design === name)
    if (one === undefined) throw new Refused('그런 디자인이 없습니다.', 'missing')
    return one
  }

  /** The draft that stands for a design: the last one that a person chose, or the newest. */
  function standsFor({ design, drafts, rounds }: KeptDesign): ProjectPage['designs'][number] {
    const chosen = rounds.flatMap(({ answer }) => (answer?.answer === 'this' ? [answer] : [])).sort((one, other) => other.at - one.at)[0]
    const { n, state, why, shots } = drafts.find(draft => draft.n === chosen?.draft) ?? drafts[0]!
    return { design, draft: n, state, why, shots }
  }

  function pieceOf(sha: unknown, start: unknown, orElse: string, most?: unknown): Piece {
    const file = files.get(String(sha))
    if (file === undefined) throw new Refused(orElse)
    const from = Number(start ?? 0)
    const part = file.bytes.subarray(from, from + Math.min(piece, Number(most ?? piece)))
    const next = from + part.length
    return {
      sha: String(sha), type: file.type, bytes: file.bytes.length, from, base64: base64(part),
      ...(next < file.bytes.length ? { next } : {}),
    }
  }

  function codeIn(tar: string): Code {
    const file = files.get(tar), [first, ...rest] = file?.entries ?? []
    if (file === undefined || first === undefined) throw new Refused('파일 목록을 읽지 못했습니다.')
    return { tar, bytes: file.bytes.length, files: [first, ...rest], begin: file.begin }
  }

  /** Those that have room together, as the worker gives them. The first always has. */
  function picturesOf(asked: Readings['pictures']['of']): readonly (Piece | Unread)[] {
    const given: (Piece | Unread)[] = []
    let taken = 0
    for (const { sha, from, most } of asked) {
      try {
        const one = pieceOf(sha, from, '그런 그림이 없습니다.', most)
        const size = (one.next ?? one.bytes) - from
        if (taken > 0 && taken + size > piece) break
        taken += size
        given.push(one)
      } catch (error) {
        if (!(error instanceof Refused)) throw error
        given.push({ sha, say: error.message })
      }
    }
    return given
  }

  function work(action: Readonly<Record<string, unknown>>): unknown {
    switch (action.kind) {
      case 'board':
        return {
          waiting: rounds().filter(open).sort((one, other) => one.at - other.at),
          cards: Object.fromEntries(designs.map(one => [one.design, cardOf(one)])),
          designs: designs.map(cardOf),
        }
      case 'design':
        return { pins: [], releases: [], readers: [], ...designOf(action.design), lang: 'ko' }
      case 'project': {
        const its = inProject(action.project)
        return {
          project: action.project, keepers: inAll(its), designs: its.map(standsFor), ...shared(its.map(({ design }) => design)),
        }
      }
      case 'let_in': {
        const { project, keeper } = action as unknown as Acts['let_in']
        const its = inProject(project)
        if (its.length === 0) throw new Refused('그 프로젝트는 이제 없습니다.', 'missing')
        for (const one of its) if (!inside(one).includes(keeper)) one.readers = [...one.readers ?? [], keeper]
        return { keepers: inAll(its) }
      }
      case 'arrange': {
        const { project, was = project, into, out } = action as unknown as Acts['arrange']
        const named = into.map(designOf)
        out.forEach(designOf)
        const had = inProject(was)
        if (action.was !== undefined && had.length === 0) throw new Refused('그 프로젝트는 이제 없습니다.', 'missing')
        for (const one of had) one.project = out.includes(one.design) ? undefined : project
        for (const one of named) one.project = project
        return {}
      }
      case 'flows':
        return { entries: flows.filter(({ flow }) => flow.design === action.design && flow.draft === action.draft)
          .map(({ flow, revision }) => ({ name: flow.name, revision })) }
      case 'flow': {
        const file = flows.find(({ flow, revision }) => flow.design === action.design && flow.draft === action.draft
          && flow.name === action.name && revision === action.revision)
        if (!file) throw new Refused('저장한 동작이 없습니다.')
        return file
      }
      case 'save_flow': {
        const { flow, revision } = readFlowFile({ flow: action.flow, revision: action.previous })
        const latest = flows.find(f => f.flow.design === flow.design && f.flow.draft === flow.draft && f.flow.name === flow.name)
        if ((latest?.revision ?? 0) !== revision) throw new Refused('다른 판이 있습니다.')
        flows.unshift({ flow, revision: revision + 1 })
        return { revision: revision + 1 }
      }
      case 'elements': {
        const one = designOf(action.design)
        const shot = one.drafts.find(({ n }) => n === action.draft)?.shots.find(item => item.frame === action.frame)
        if (!shot || shot.picture !== action.picture) throw new Refused('이 화면의 측정값이 없습니다.')
        return { elements: boxes.get(shot.picture) ?? [], colours: [], sizes: [] }
      }
      // It draws nothing. A test that looks at a changed page gives its picture and its boxes itself.
      case 'hand_preview': {
        const shots = designOf(action.design).drafts.find(({ n }) => n === action.draft)?.shots
        const shot = shots?.find(({ frame }) => frame === action.frame)
        if (shot === undefined) throw new Refused('이 크기로 그린 화면이 없습니다.')
        const { picture, width, height } = shot
        return { elements: [], colours: [], sizes: [], picture, width, height }
      }
      case 'hand_apply': {
        const one = designOf(action.design)
        const from = one.drafts.find(({ n }) => n === action.draft)
        if (from === undefined) throw new Refused('그런 시안이 없습니다.')
        const n = Math.max(...one.drafts.map(draft => draft.n)) + 1
        one.drafts = [{ ...from, n, from: from.n, note: String(action.note ?? ''), at: Date.now() / 1000 }, ...one.drafts]
        return { draft: n, from: from.n, state: 'drawn' }
      }
      case 'element_sources':
      case 'set_element_sources': {
        const key = JSON.stringify([action.design, action.draft, action.mark])
        const previous: SourceSnapshot = sources.get(key) ?? { revision: 0 }
        if (action.kind === 'element_sources') return previous
        const links = (value: unknown): ElementSources => {
          if (!isRecord(value)) throw new Refused('코드 주소가 없습니다.')
          const { view, behavior } = value
          if ((view !== undefined && typeof view !== 'string') || (behavior !== undefined && typeof behavior !== 'string')) {
            throw new Refused('주소를 읽을 수 없습니다.')
          }
          return { view, behavior }
        }
        const next = links(action.next)
        if (next.view === previous.view && next.behavior === previous.behavior) return previous
        if (action.revision !== previous.revision) throw new Refused('구현 링크가 바뀌었습니다.')
        const saved = { ...next, revision: ++revision }
        sources.set(key, saved)
        return saved
      }
      case 'pin': {
        const one = designOf(action.design)
        const { draft, frame, picture, picked, x, y, say } = action as unknown as Pin
        const shot = one.drafts.find(({ n }) => n === draft)?.shots.find(shown => shown.frame === frame)
        if (shot === undefined || x >= shot.width || y >= shot.height) throw new Refused('그런 자리가 없습니다.')
        const pin: Pin = {
          id: lastPin += 1, draft, frame, picture, picked, x, y, say, ...pinTarget?.(shot, x, y),
          ...(picked === undefined ? {} : { mark: picked }), at: Date.now() / 1000,
        }
        one.pins = [...one.pins ?? [], pin]
        return pin
      }
      case 'unpin': {
        const one = designOf(action.design)
        one.pins = one.pins?.filter(({ id }) => id !== action.id)
        return {}
      }
      case 'implementation':
      case 'unlink_implementation': {
        const one = designOf(action.design)
        const current = one.drafts.find(row => row.n === action.draft)
        if (!current) throw new Refused('그런 시안이 없습니다.')
        const url = action.kind === 'implementation' ? action.url : undefined
        if (url !== undefined && typeof url !== 'string') throw new Refused('주소를 읽을 수 없습니다.')
        if (url !== current.implementation && action.previous !== current.implementation) throw new Refused('구현 링크가 바뀌었습니다.')
        one.drafts = one.drafts.map(row => row === current ? { ...row, implementation: url } : row)
        return {}
      }
      case 'reader': {
        const one = designOf(action.design)
        const { keeper, enabled } = action as { readonly keeper: string; readonly enabled: boolean }
        const others = (one.readers ?? []).filter(name => name !== keeper)
        one.readers = enabled ? [...others, keeper] : others
        return { readers: one.readers }
      }
      case 'release_files': {
        const release = designOf(action.design).releases?.find(entry => entry.tar === action.tar)
        if (!release) throw new Refused('그런 판이 없습니다.')
        return codeIn(release.tar)
      }
      case 'code': {
        const tar = pack(designOf(action.design), Number(action.draft))
        return { code: tar === undefined ? null : codeIn(tar) }
      }
      case 'pictures': return { pictures: picturesOf(action.of as Readings['pictures']['of']) }
      case 'page': {
        const draft = designOf(action.design).drafts.find(({ n }) => n === action.draft)
        return pieceOf(draft?.page, action.from, '지금은 이 시안의 페이지가 없습니다.')
      }
      default:
        throw new Refused(`모르는 일입니다: ${String(action.kind)}`)
    }
  }

  const reply = (body: unknown, status = 200) =>
    new Response(JSON.stringify(body), { status, headers: { 'Content-Type': 'application/json' } })

  /** A worker that starts again is another one. */
  const instance = () => `studio-${started}`

  function operate(body: Record<string, unknown>): Response {
    const meant = body.installation_id === installation && body.addon_id === 'design-studio'
    if (state !== 'running' || !meant) return reply({ error: 'no such worker runs' }, 409)
    const { action } = body.arguments as { readonly action: Readonly<Record<string, unknown>> }
    calls.push(action)
    try {
      return reply({ status: 'confirmed', result: work(action) })
    } catch (error) {
      if (!(error instanceof Refused)) throw error
      return reply({ status: 'failed_before_effect', result: { code: error.code, message: error.message } })
    }
  }

  function takeAnswer(body: Record<string, unknown>): Response {
    const { ask_id, answers: given } = body as { readonly ask_id: string; readonly answers: readonly Submission[] }
    const round = rounds().find(({ ask }) => ask === ask_id)
    if (body.declaration_id !== installation || round === undefined) return reply({ error: 'no such question' }, 404)
    if (!open(round) || kept.has(ask_id)) return reply({ error: 'answered before', state: 'answered', ask_id, answered_at: round.at }, 409)
    const unanswered = questionsOf(round).filter(({ question_id }) => !given.some(answer => answer.question_id === question_id))
    if (unanswered.length > 0) return reply({ error: 'not every question is answered', invalid_answers: unanswered.map(one => one.question_id) }, 400)
    answers.push({ ask_id, answers: given })
    kept.set(ask_id, given)
    return reply({
      recorded: true, declaration_id: installation, ask_id, answer_count: given.length,
      told: called ? { keeper: round.who, delivered: true } : { keeper: round.who, delivered: false, detail: 'it has not called this plugin' },
    })
  }

  return {
    calls,
    answers,
    hear,
    /** Another worker runs from now on. */
    restart() { started += 1; state = 'running' },
    /** The worker stops: it is only starting again, or it is gone and the installation with it. */
    stop(next: 'starting' | 'gone') { state = next },
    /** The host has not seen the Keeper call the plugin, so no answer goes to it. */
    unseen() { called = false },
    /** The plugin list with this installation, as the Relay reading answers it. */
    addons: () => laneAddonsRelayData({
      configuration: {
        directory: '/ws/.masc/lane-addons', complete: true, issues: [],
        declarations: state === 'gone' ? [] : [{
          id: installation, source_path: `/ws/.masc/lane-addons/${installation}.toml`, enabled: true, instance_id: instance(),
          source_revision: 's', desired_revision: 'd', title: 'Design Studio',
          application: state === 'running' ? { kind: 'applied', instance_id: instance() } : { kind: 'starting' },
        }],
      },
      instances: state !== 'running' ? [] : [{
        instance_id: instance(), addon_id: 'design-studio', title: 'Design Studio', revision: 'r', incarnation: instance(),
        run_id: 'studio', runtime_presence: 'live', stopping: false, phase: { kind: 'attached' }, observation_seq: 1, rows_count: 0,
        action_schema: null,
      }],
      rows: [], coverage: [],
    }),
    /** Answers the board's own requests. `undefined` for every other one. */
    async fetch(url: string, init?: RequestInit): Promise<Response | undefined> {
      const path = new URL(url, 'http://localhost').pathname
      const body = typeof init?.body === 'string' ? JSON.parse(init.body) as Record<string, unknown> : {}
      switch (path) {
        case '/api/v1/lane-addons/operator': return await between(path, body) ?? operate(body)
        case '/api/v1/lane-addons/ask-answer': return await between(path, body) ?? takeAnswer(body)
        case '/api/v1/lane-addons/asks':
          return await between(path, body) ?? reply({
            asks: rounds().filter(round => open(round) && !kept.has(round.ask)).map(round => ({
              declaration_id: installation, addon_id: 'design-studio', title: 'Design Studio', ask_id: round.ask, asked_at: round.at,
              context: `**${round.design}** · ${designs.find(one => one.design === round.design)?.brief ?? ''}`,
              keeper: { name: round.who, called },
              questions: questionsOf(round),
            })),
          })
        default: return undefined
      }
    },
  }
}
