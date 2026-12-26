// How a page stands once nothing on it moves any more. It is drawn so, and that
// is the same each time. The functions run inside the page.

/** When an animation that is written in a drawing begins, and how long and how often it goes, in ms. None while it waits for a click. */
export function paceOf(a: SVGAnimationElement): { readonly delay: number; readonly duration: number; readonly rounds: number | null } | undefined {
  const inMs = (read: () => number) => { try { return read() * 1000 } catch { return undefined } }
  const delay = inMs(() => a.getStartTime()), often = a.getAttribute('repeatCount')
  if (delay === undefined) return undefined
  return { delay, duration: inMs(() => a.getSimpleDuration()) ?? 0, rounds: [often, a.getAttribute('repeatDur')].includes('indefinite') ? null : Number(often) || 1 }
}

/** What never ends is drawn in the first quarter of its round in which it shows most. */
function stopAtBest(go: (quarter: number) => void, shows: () => number): void {
  const at = (quarter: number) => { go(quarter); return shows() }
  go([1, 2, 3].reduce((best, quarter) => (at(quarter) > at(best) ? quarter : best), 0))
}

/** The animations of a drawing share one clock. It stops when all has ended that ends. */
function settleDrawings(): void {
  const JUST_AFTER = 1
  for (const svg of document.querySelectorAll<SVGSVGElement>('svg:not(svg svg)')) {
    const all = [...svg.querySelectorAll<SVGAnimationElement>('animate, animateTransform, animateMotion, set')]
    if (!all.length || svg.animationsPaused()) continue
    svg.pauseAnimations()
    // An animation can begin more than once, and tells of the time that comes next.
    svg.setCurrentTime(0)
    const paced = all.flatMap(a => { const pace = paceOf(a); return pace && a.targetElement ? [{ ...pace, who: a.targetElement }] : [] })
    const endless = paced.filter(p => p.rounds === null), round = Math.max(0, ...endless.map(p => p.duration))
    const from = Math.max(0, ...paced.map(p => (p.rounds === null ? p.delay : p.delay + p.duration * p.rounds + JUST_AFTER)))
    stopAtBest(quarter => { svg.setCurrentTime((from + (round * quarter) / 4) / 1000) }, () => endless.reduce((sum, { who }) => sum + Number(getComputedStyle(who).opacity), 0))
  }
}

/** Entrances are drawn as they end. */
function settle(): void {
  for (const a of document.getAnimations()) {
    if (a.timeline !== document.timeline) continue
    try { a.finish() } catch {
      const { effect } = a, { delay = 0, duration } = effect?.getTiming() ?? {}, round = typeof duration === 'number' ? duration : 0
      a.pause()
      stopAtBest(quarter => { a.currentTime = delay + (round * quarter) / 4 }, () => (effect instanceof KeyframeEffect && effect.target ? Number(getComputedStyle(effect.target, effect.pseudoElement).opacity) : 1))
    }
  }
  settleDrawings()
}

/** Ends all that goes with time. What has its colour from what holds it begins to change when that has ended, and so on down. */
export function settleAll(): void {
  const DEEPEST = 20
  for (let i = 0; i < DEEPEST; i++) {
    settle()
    if (!document.getAnimations().some(a => a.timeline === document.timeline && a.playState === 'running')) return
  }
}
settleAll.uses = [paceOf, stopAtBest, settleDrawings, settle]

/**
 * Stops all that goes with the scroll, and says whether there is any. A picture
 * shows the whole of a page, and nobody has scrolled it. So what goes with its
 * own way over the screen is drawn as whoever reads it has it: in the middle of
 * the screen, or as near to that as the page can be scrolled. What goes with
 * the scroll itself, such as a bar that grows, is drawn as it is now.
 */
export async function settleScrolled(): Promise<boolean> {
  const all = document.getAnimations().flatMap(a => (a.timeline instanceof ScrollTimeline ? [{ a, line: a.timeline }] : [])), page = document.scrollingElement
  if (!all.length || !page) return false
  // The browser finds out where each of them begins when it draws next, and only for those that run.
  for (const { a } of all) a.play()
  const next = page.animate(null, 1)
  await next.ready
  next.cancel()
  // A page is scrolled one way.
  const most = Math.max(page.scrollWidth - innerWidth, page.scrollHeight - innerHeight)
  const shares = all.map(({ a: { startTime: begins, currentTime: now }, line }) => {
    // Nothing goes with the scroll of what cannot be scrolled.
    if (!(begins instanceof CSSUnitValue) || !(now instanceof CSSUnitValue)) return undefined
    if (!(line instanceof ViewTimeline) || line.source !== page) return now.value
    const { startOffset: comes, endOffset: goes } = line
    if (!(comes instanceof CSSUnitValue) || !(goes instanceof CSSUnitValue)) return now.value
    const middle = Math.max(0, Math.min(most, (comes.value + goes.value) / 2))
    return (100 * (middle - comes.value)) / (goes.value - comes.value) - begins.value
  })
  for (const [i, { a }] of all.entries()) {
    const share = shares[i]
    a.pause()
    if (share !== undefined) a.currentTime = CSS.percent(share)
  }
  return true
}

export async function rest(): Promise<void> {
  settleAll()
  // What goes with the scroll can set something going that has a time.
  if (await settleScrolled()) settleAll()
}
rest.uses = [...settleAll.uses, settleAll, settleScrolled]
