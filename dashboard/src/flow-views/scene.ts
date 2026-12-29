/**
 * The data supplied to a picture by its host.
 *
 * Plain values without a signal, a Relay type or a server word in them. The host makes them, and a look
 * reads nothing else. Times are Unix seconds. `null` means "not known": it could not be read, or the server does
 * not say. A look leaves it out or marks it as unknown. It never draws it as 0.
 */

import { countActivity, type KeeperActivity } from '../lib/keeper-activity'

export const HALF_HOUR_SEC = 1800
/** Half hours in the last day, the one still running among them. */
export const DAY_SLOTS = 48
/** How many colours a look keeps for flows. */
export const FLOW_TINTS = 16

/**
 * `DAY_SLOTS` counts, oldest first. The first half hour starts at `FlowScene.dayStartsAt`. A half hour before the
 * server began to count, or after the last answer that came, is null.
 */
export type DayCounts = readonly (number | null)[]

export interface SceneKeeper {
  readonly name: string
  readonly group: string | null
  readonly activity: KeeperActivity
  /** Unix seconds when this turn began, if reported. */
  readonly turnStartedAt: number | null
  /** Last instant through which its duration is known. Null while the turn clock is live. */
  readonly turnUntil: number | null
  /** What the running turn does, as the Keeper list says it. */
  readonly doing: string | null
  /** The tool the running turn waits for. */
  readonly tool: string | null
  readonly task: string | null
  /** The newest words the running turn has written. */
  readonly tail: string | null
  /** Work in its queue that no turn has taken. */
  readonly backlog: number | null
  /** One example of each kind of work in the backlog, in words. Empty when they were not read. */
  readonly queued: readonly string[]
  /** Rows of its queue that wait for their time. */
  readonly scheduled: number | null
  /** How full its context was when its last turn ended, in whole percent. */
  readonly contextPct: number | null
  /** The turns that ended in each half hour. */
  readonly turns: DayCounts | null
}

/** Another source may have advanced the scene clock without observing this turn. */
export function turnSeconds(k: SceneKeeper, unix: number): number | null {
  if (k.activity !== 'turning' || k.turnStartedAt === null) return null
  return Math.max(0, Math.min(unix, k.turnUntil ?? unix) - k.turnStartedAt)
}

export interface SceneGroup {
  readonly id: string
  readonly name: string
  readonly members: readonly string[]
}

/** Rows that lines added to queues and that are not done. A row stays until the turn that took it ends. */
export interface SceneWaiting {
  readonly count: number
  readonly oldestAt: number | null
  /** The Keepers whose running turn took some of these rows. Null when the server could not tell. */
  readonly takenBy: readonly string[] | null
}

/** The newest event of a line did not reach everybody it was meant for, and nothing was delivered since. */
export interface SceneLost {
  readonly at: number
  /** The event, in the words of the rack. */
  readonly what: string
  /** Why, in the words of the rack. */
  readonly why: string
}

/** One end of a line: the module it leaves or reaches. */
export interface SceneEnd {
  /** The module's address. One module has one key in every flow. */
  readonly key: string
  readonly kind: 'keeper' | 'group' | 'other'
  readonly title: string
  /**
   * The Keepers that stand there: the Keeper itself, the members of a group, nobody for the other kinds. Each is in
   * `FlowScene.keepers`: a Keeper that a line names and the workspace no longer has stands nowhere.
   */
  readonly keepers: readonly string[]
}

/** What went over some cables in the last day, and what of it still waits. */
export interface ScenePassage {
  readonly day: DayCounts | null
  /** The sum of `day`. */
  readonly delivered: number | null
  readonly lastAt: number | null
  readonly waiting: SceneWaiting | null
  /** Null when nothing was lost, when that is not known, and while the flow is off. */
  readonly lost: SceneLost | null
}

export interface SceneEvent {
  /** The source port's opaque address, independent of its display name. */
  readonly key: string
  readonly title: string
  /** Null when the server has not reported whether this port can emit. */
  readonly produced: boolean | null
}

/** Every cable of a flow that runs from one module to one other. */
export interface SceneLine extends ScenePassage {
  /** Stays the same while both ends stay. */
  readonly id: string
  readonly from: SceneEnd
  readonly to: SceneEnd
  readonly events: readonly SceneEvent[]
}

/** Every line of a flow that ends at one module. Its waiting rows are the receiver's, whoever sent them. */
export interface SceneReceiver extends ScenePassage {
  readonly end: SceneEnd
  /** The cables counted at this address, in id order. Changing the selection is not a delivery. */
  readonly cableIds?: readonly string[]
}

export interface SceneFlow extends ScenePassage {
  readonly id: string
  /** The owner's name for it: 6 to 50 characters today. */
  readonly name: string
  /** Empty when the owner wrote none. */
  readonly description: string
  readonly on: boolean
  /** `other` belongs to a person who is not the reader. */
  readonly owner: 'shared' | 'mine' | 'other'
  /** False when the server would refuse a change by the reader. */
  readonly canChange: boolean
  /** Which of the `FLOW_TINTS` colours is its own. It keeps the colour when other flows come and go. */
  readonly tint: number
  /** It holds approval rules, with or without lines. */
  readonly holdsRules: boolean
  /** Empty for a patch that holds only approval rules, and for one whose last line was taken out. */
  readonly lines: readonly SceneLine[]
  readonly receivers: readonly SceneReceiver[]
}

/** A question of a Keeper that waits for a person. */
export interface SceneAsk {
  readonly id: string
  readonly keeper: string
  readonly askedAt: number | null
  readonly text: string
  /** How many questions it holds. `text` is the first. */
  readonly questionCount: number
  /** False when this person may read it and not answer it. */
  readonly canAnswer: boolean
}

export interface FlowScene {
  /** Start of the first half hour of every `DayCounts` here. */
  readonly dayStartsAt: number
  /** Every Keeper in the current view, by name. */
  readonly keepers: readonly SceneKeeper[]
  readonly groups: readonly SceneGroup[]
  /** Busiest first. The same array as before while no flow changed. */
  readonly flows: readonly SceneFlow[] | null
  /** Oldest first. */
  readonly asks: readonly SceneAsk[] | null
  readonly diskPct: number | null
  /** Lines a hand just laid. The server has not answered yet. */
  readonly laying: readonly { readonly flow: string; readonly keeper: string }[]
}

export const activityCount = (keepers: readonly SceneKeeper[]) =>
  countActivity(keepers.map(keeper => keeper.activity))

/** A Keeper with at least this much work waiting is worth a large place. */
export const MUCH_BACKLOG = 20

/** A delivery belongs to an address within a flow. A drawn branch also belongs to a member.
 * The three identifiers are opaque, including any punctuation they contain. */
export const receiverKey = (flow: string, end: string): string => JSON.stringify([flow, end])
export const branchKey = (flow: string, end: string, keeper: string): string => JSON.stringify([flow, end, keeper])

/** The distinct senders, in cable order. Titles can be shared or changed. */
export function sourcesOf(flow: SceneFlow): readonly SceneEnd[] {
  return [...new Map(flow.lines.map(({ from }) => [from.key, from])).values()]
}

/** A single face or arch can represent a flow only when all its cables share a sender. */
export function onlySource(flow: SceneFlow): SceneEnd | undefined {
  const sources = sourcesOf(flow)
  return sources.length === 1 ? sources[0] : undefined
}

export const isSilentEvent = (event: SceneEvent) => event.produced === false

/** Only a personal jack attributes the passage to one Keeper. A group's
 * roster is current, while its counters include earlier deliveries. */
export function directKeeper(end: SceneEnd): string | undefined {
  return end.kind === 'keeper' && end.keepers.length === 1 ? end.keepers[0] : undefined
}

/** Whether this end names a Keeper that the workspace no longer has: what is sent there is lost. */
export function isGone(end: SceneEnd): boolean {
  return end.kind === 'keeper' && end.keepers.length === 0
}

/** Whether a Keeper has a place of its own: it works, or work waits for it. */
export function isPresent(keeper: SceneKeeper): boolean {
  return keeper.activity === 'turning' || (keeper.backlog ?? 0) > 0
}
