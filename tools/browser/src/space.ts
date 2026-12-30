// A task space: the tabs of one goal, under one name, and who has control.
import type { Opener, Tab } from './tab.ts'

/** `agent` works in it, `agentDelegatedToUser` was handed over while its task runs, `user` was left to the person. */
export type Ownership = 'agent' | 'agentDelegatedToUser' | 'user'
export const PROFILE = { id: 'Default', name: 'masc', isDefault: true } as const

export class Space {
  readonly id: number
  readonly name: string
  ownership: Ownership
  nextLabel: number
  readonly tabs = new Set<Tab>()
  active: Tab | undefined
  readonly #returned = new Set<() => void>()

  constructor(id: number, name: string, ownership: Ownership = 'agent', nextLabel = 1) {
    this.id = id
    this.name = name
    this.ownership = ownership
    this.nextLabel = nextLabel
  }

  give(ownership: Ownership): void {
    this.ownership = ownership
    if (ownership === 'agent') for (const tell of [...this.#returned]) tell()
  }

  /** Resolves with whether the agent has control before the time is up. */
  returned(timeout: number): Promise<boolean> {
    if (this.ownership === 'agent') return Promise.resolve(true)
    return new Promise(resolve => {
      const settle = (back: boolean) => { clearTimeout(timer); this.#returned.delete(told); resolve(back) }
      const told = () => { settle(true) }
      const timer = setTimeout(() => { settle(false) }, timeout)
      this.#returned.add(told)
    })
  }

  managed(label: string): Tab | undefined { return [...this.tabs].find(tab => tab.label === label) }

  join(tab: Tab): void {
    this.tabs.add(tab)
    this.active = tab
    if (tab.openedBy === 'agent') this.manage(tab)
  }
  /** Gives a tab a label, by which steps name it from then on. */
  manage(tab: Tab, wanted?: string): void {
    tab.label = wanted ?? `p${this.nextLabel++}`
  }
  leave(tab: Tab): void {
    this.tabs.delete(tab)
    if (this.active === tab) this.active = [...this.tabs].at(-1)
  }
}

export interface Stored { id: number; name: string; ownership: Ownership; nextLabel: number; pages: { label: string | null; openedBy: Opener; url: string }[] }
export const stored = (space: Space): Stored => ({
  id: space.id, name: space.name, ownership: space.ownership, nextLabel: space.nextLabel,
  pages: [...space.tabs].map(tab => ({ label: tab.label ?? null, openedBy: tab.openedBy, url: tab.returning ?? tab.page.url() })),
})
