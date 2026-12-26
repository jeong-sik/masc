// Puts elements of a page into a state, as somebody's hand would, and lets them
// go again. Attributes and the browser's own dialogs do some of it, and its
// inspector does what only a hand brings about. No script of the page runs.
import type { State } from '../protocol.ts'
import { HELD } from './able.ts'
import type { Drawing } from './look.ts'

/** Under this name the page keeps how to take back what was done to it. */
const UNDO = 'designUndo'
/** Holds the pseudo-classes that the inspector is to force on an element, until it has. */
const FORCE = 'data-design-force'

export interface Hold {
  /** Puts these of the elements that were found into the state, or those that are written so out of it. Gives the names of the animations that begin with that. */
  put(state: State, which: readonly number[]): Promise<readonly string[]>
  /** Lets them all go. */
  back(): Promise<void>
}

/** Runs inside the page, so it holds everything it uses. Gives the pseudo-classes to force, in the order of the elements that ask for them. */
function turn(state: State, which: readonly number[], HELD: string, UNDO: string, FORCE: string): string[][] {
  const held: readonly HTMLElement[] = Reflect.get(globalThis, HELD) ?? [], undo: (() => void)[] = []
  Reflect.set(globalThis, UNDO, undo)
  const set = (e: Element, name: string, value: string | null) => {
    const put = (v: string | null) => { if (v === null) e.removeAttribute(name); else e.setAttribute(name, v) }, was = e.getAttribute(name)
    undo.push(() => { put(was) })
    put(value)
  }
  const flip = (e: Element, name: string) => { set(e, name, e.getAttribute(name) === 'true' ? 'false' : 'true') }
  const ask = (e: Element, ...classes: readonly string[]) => { e.setAttribute(FORCE, [...new Set([...(e.getAttribute(FORCE)?.split(' ') ?? []), ...classes])].join(' ')) }
  /** A pointer over an element is over all that hold it, and over a label it is over the field of that. */
  const point = (e: HTMLElement, ...classes: readonly string[]) => {
    for (let over: Element | null = e; over; over = over.parentElement) ask(over, ...classes)
    const field = e.closest('label')?.control
    if (field) ask(field, ...classes)
  }
  const named = (e: Element, name: string) => document.getElementById(e.getAttribute(name) ?? '')

  const open = (e: HTMLElement) => {
    const thing = e.matches('dialog, [popover]') ? e : named(e, 'popovertarget') ?? named(e, 'commandfor')
    if (e instanceof HTMLDetailsElement) e.open = !e.open
    else if (thing?.hasAttribute('popover')) { thing.showPopover(thing === e ? {} : { source: e }); undo.push(() => { thing.hidePopover() }) }
    else if (thing instanceof HTMLDialogElement) {
      if (thing.open) set(thing, 'open', null)
      else { thing.showModal(); undo.push(() => { thing.close() }) }
    } else if (e.hasAttribute('aria-expanded')) {
      // On the page a script does this.
      const shuts = e.getAttribute('aria-expanded') === 'true', controlled = named(e, 'aria-controls')
      flip(e, 'aria-expanded')
      if (controlled) set(controlled, 'hidden', shuts ? '' : null)
      if (controlled?.hasAttribute('aria-hidden')) flip(controlled, 'aria-hidden')
    } else {
      const goal = document.getElementById(e.getAttribute('href')?.slice(1) ?? '')
      if (goal) ask(goal, 'target')
    }
    // A press leaves no ring on what it opens.
    if (document.activeElement instanceof HTMLElement) document.activeElement.blur()
  }
  /** What holds several of which one is chosen at a time. */
  const GROUPS = new Map([['tab', '[role="tablist"]'], ['radio', '[role="radiogroup"]'], ['option', '[role="listbox"]'], ['menuitemradio', ':is([role="group"], [role="menu"])']])
  const check = (e: HTMLElement) => {
    if (e instanceof HTMLInputElement) { e.checked = !e.checked; return }
    const name = ['aria-pressed', 'aria-selected', 'aria-checked'].find(name => e.hasAttribute(name)) ?? (e.matches('[role="tab"], [role="option"]') ? 'aria-selected' : 'aria-checked')
    flip(e, name)
    const role = e.getAttribute('role') ?? '', holds = GROUPS.get(role)
    const group = holds && e.getAttribute(name) === 'true' ? e.closest(`${holds}:not([aria-multiselectable="true"])`) : null
    if (!group) return
    // On the page a script lets go of the one that was chosen, and shows the panel of the new one instead.
    const comes = named(e, 'aria-controls')
    for (const other of group.querySelectorAll(`[role="${role}"][${name}="true"]`)) if (other !== e) {
      const goes = named(other, 'aria-controls')
      set(other, name, 'false')
      if (goes && comes?.hasAttribute('hidden')) set(goes, 'hidden', '')
    }
    if (comes) set(comes, 'hidden', null)
  }
  const disable = (e: HTMLElement) => {
    // A button that only says that it cannot be used can still have the focus.
    if (e.hasAttribute('disabled') || e.getAttribute('aria-disabled') === 'true') for (const name of ['disabled', 'aria-disabled']) set(e, name, null)
    else if (e.matches('button, input, select, textarea')) set(e, 'disabled', '')
    else set(e, 'aria-disabled', 'true')
  }
  const spoil = (e: HTMLElement) => {
    const right = e.getAttribute('aria-invalid') === 'true'
    set(e, 'aria-invalid', right ? null : 'true')
    if (right || !(e instanceof HTMLInputElement || e instanceof HTMLSelectElement || e instanceof HTMLTextAreaElement)) return
    e.setCustomValidity('wrong')
    undo.push(() => { e.setCustomValidity('') })
    // It waits until somebody has typed.
    ask(e, 'user-invalid')
  }

  // One radio that is checked takes the mark from another, and one of several details that is opened can close another.
  const boxes = [...document.querySelectorAll('input')].map(e => [e, e.checked] as const), folds = [...document.querySelectorAll('details')].map(e => [e, e.open] as const)
  undo.push(() => { for (const [e, was] of boxes) e.checked = was; for (const [e, was] of folds) e.open = was })
  for (const e of which.flatMap(i => held[i] ?? [])) {
    switch (state) {
      case 'hover': point(e, 'hover'); break
      // The ring is for whoever came by the keyboard.
      case 'focus': ask(e, 'focus', 'focus-visible'); break
      case 'pressed': point(e, 'hover', 'active'); if (e.tabIndex >= 0) ask(e, 'focus'); break
      case 'open': open(e); break
      case 'checked': check(e); break
      case 'disabled': disable(e); break
      case 'wrong': spoil(e); break
    }
  }
  return [...document.querySelectorAll(`[${FORCE}]`)].map(e => e.getAttribute(FORCE)!.split(' '))
}

/** Takes the marks away, and names the animations that run. In a page at rest none does. */
function begun(FORCE: string): string[] {
  for (const e of document.querySelectorAll(`[${FORCE}]`)) e.removeAttribute(FORCE)
  return [...new Set(document.getAnimations().flatMap(a => (a instanceof CSSAnimation && a.playState === 'running' ? [a.animationName] : [])))]
}

function letGo(UNDO: string): void {
  const undo: (() => void)[] = Reflect.get(globalThis, UNDO) ?? []
  while (undo.length) undo.pop()!()
}

/** For a drawing in which `readAble` has found some elements. */
export async function holding({ run, call, settle }: Pick<Drawing, 'run' | 'call' | 'settle'>): Promise<Hold> {
  await call('DOM.enable')
  await call('CSS.enable')
  // Asked for once more, the document forgets every node, and with it what was forced on them.
  const { root } = await call('DOM.getDocument', { depth: 0 }) as { root: { nodeId: number } }
  const force = (nodeId: number, forcedPseudoClasses: readonly string[]) => call('CSS.forcePseudoState', { nodeId, forcedPseudoClasses })
  let forced: readonly number[] = []
  return {
    async put(state, which) {
      const wanted = await run(turn, state, which, HELD, UNDO, FORCE)
      const { nodeIds } = await call('DOM.querySelectorAll', { nodeId: root.nodeId, selector: `[${FORCE}]` }) as { nodeIds: number[] }
      forced = nodeIds
      await Promise.all(nodeIds.map((id, i) => force(id, wanted[i] ?? [])))
      return run(begun, FORCE)
    },
    async back() {
      await Promise.all(forced.map(id => force(id, [])))
      forced = []
      await run(letGo, UNDO)
      // What moves back is not to be taken for what begins with the next one.
      await settle()
    },
  }
}
