// A task space: the tabs of one goal, under one name, and who has control.
// What the pages are called is the SDK's to remember (its page ledger).
import type { Fields, Json } from './errors.ts'

/** `agent` works in it, `agentDelegatedToUser` was handed over while its task runs, `user` was left to the person. */
export type Ownership = 'agent' | 'agentDelegatedToUser' | 'user'
export const PROFILE = { id: 'Default', name: 'masc', isDefault: true } as const

/** One tab, as the browser tells of it. */
export interface Tab {
  readonly targetId: string
  /** The tab that opened it. */
  readonly opener: string | undefined
  space: Space | undefined
  url: string
  title: string
  /** The page that a tab opened again is still on its way to. */
  returning: string | undefined
  /** A script has worked in it. */
  used: boolean
  /** An empty tab that only keeps its space. It makes way for the next one. */
  spare: boolean
  /** A script asked to close it. */
  closing: boolean
  /** It goes on drawing while another tab is in front of it. */
  awake: boolean
  /** This process's own session in it, which hears of its dialogs. */
  watched: Promise<string | undefined>
  /** The dialog that is open in it. */
  dialog: Fields | undefined
  /** The hosts whose documents it may ask for, where a script keeps it to some, and the one it wanted to go to last if that is none of them. */
  kept: { readonly hosts: ReadonlySet<string>; left: string | undefined } | undefined
}

export class Space {
  readonly id: number
  name: string
  ownership: Ownership
  readonly tabs = new Set<Tab>()
  active: Tab | undefined

  constructor(id: number, name: string, ownership: Ownership = 'agent') { this.id = id; this.name = name; this.ownership = ownership }

  join(tab: Tab): void { tab.space = this; this.tabs.add(tab); this.active = tab }
  leave(tab: Tab): void {
    this.tabs.delete(tab)
    const left = [...this.tabs]
    if (this.active === tab) this.active = left.at(-1)
  }

  listed(): Json {
    return { taskId: this.name, id: this.id, name: this.name, createdBy: 'agent', ownership: this.ownership, profileId: PROFILE.id, profileName: PROFILE.name,
      recentTabTitles: [...this.tabs].reverse().map(tab => tab.title) }
  }
  listTabs(): Json {
    return [...this.tabs].map((tab, index) => ({ index, targetId: tab.targetId, url: tab.returning ?? tab.url, title: tab.title, active: tab === this.active }))
  }
}

export interface Stored { id: number; name: string; ownership: Ownership; pages: { targetId: string; url: string }[] }
// A page that is kept to some hosts is not opened again: it would ask for its document before anything keeps it.
export const stored = ({ id, name, ownership, tabs }: Space): Stored => ({
  id, name, ownership, pages: [...tabs].filter(({ kept }) => kept === undefined).map(({ targetId, returning, url }) => ({ targetId, url: returning ?? url })),
})
