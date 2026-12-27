// What came of a draft: its pictures, and all that is told of them.
import { type A11yCheck, evaluateSemanticA11y } from './a11y.ts'
import { below, type Below } from './between.ts'
import { type BriefFinding, checkBriefFidelity } from './brief.ts'
import type { Built } from './built.ts'
import type { Composed, Cut } from './compose.ts'
import { type Font, fontsIn } from './drawn-fonts.ts'
import { asWritten, type Drawn, type Frame, type Seen } from './eyes/look.ts'
import type { Written } from './eyes/styles.ts'
import type { CustomFontReport, Lacking, Unfetched, Unheld } from './fonts.ts'
import { SCREEN } from './foundation.ts'
import { house } from './house.ts'
import { unnamed, unused } from './names.ts'
import { hold } from './promises.ts'
import type { Bound } from './protocol.ts'
import { type Leads, sayCrowded } from './specimen/crowded.ts'
import { isJudged } from './specimen.ts'
import { type Stray, strays } from './stray.ts'
import type { Job } from './studio.ts'
import { type Shared, usualIn } from './usual.ts'
import type { Values } from './values.ts'

export interface Shown {
  readonly seen: Seen
  readonly picture: Buffer
  readonly glance: Buffer
  /** The parts on it. */
  readonly built: Built
}

export interface Dressed {
  readonly cuts: readonly Cut[]
  readonly unfetched: readonly Unfetched[]
  readonly lacking: readonly Lacking[]
  readonly unheld: readonly Unheld[]
  readonly custom: readonly CustomFontReport[]
  readonly leads: Leads
}

/** What came of the page. */
export interface Leaf {
  readonly composed: Composed
  /** The page as it stands alone, with parts, fonts and pictures inside it. */
  readonly html: string
  readonly shown: readonly Shown[]
  /** Measured without a picture, at widths that nobody asked for. */
  readonly glimpsed: readonly Seen[]
  /** Not looked at, though the page can break there. */
  readonly left: readonly Frame[]
  readonly dressed: Dressed
  readonly drawn: readonly Drawn[]
  readonly styles: readonly Written[]
  readonly refused: readonly string[]
}

export interface Made extends Omit<Composed, 'source' | 'drawn' | 'leaving' | 'outside' | 'leads'> {
  /** Nobody has written a page yet. Then nothing is held to a promise about one, and nothing is told of the styles of the specimen, which no author can mend. */
  readonly specimen: boolean
  /** The decided leads at which its lines lay on each other, before they were moved apart. */
  readonly crowded: readonly string[]
  /** The page as it stands alone, with parts, fonts and pictures inside it. */
  readonly page: string
  readonly shown: readonly Shown[]
  /** Widths that nobody asked for, some of them measured without a picture. What is below all of them is told where no reason stands behind the screens. */
  readonly between: { readonly measured: readonly Frame[]; readonly left: readonly Frame[]; readonly below: Below | undefined }
  /** What the foundation promises and what every drawing does, with all that was measured. */
  readonly bounds: readonly Bound[]
  readonly fonts: readonly Font[]
  /** The families that it has the fonts of, in lower case. */
  readonly carried: readonly string[]
  readonly unfetched: readonly Unfetched[]
  readonly lacking: readonly Lacking[]
  readonly unheld: readonly Unheld[]
  readonly stray: readonly Stray[]
  /** Custom properties that nothing gives a value. */
  readonly unnamed: readonly string[]
  /** Names of the foundation that nothing uses. */
  readonly unused: readonly string[]
  /** The addresses that it would fetch from outside, whether they were left out of it or the browser asked for them. */
  readonly refused: readonly string[]
  /** Structured a11y checks recorded separately from WCAG 2.2 house bounds (APCA and semantic checks). */
  readonly a11y: readonly A11yCheck[]
  /** Concrete factual entities on the page that do not appear in `brief`. */
  readonly briefFindings: readonly BriefFinding[]
  /** What it shares with many pages that models drew, read where it is widest, and in the light if it was drawn so. */
  readonly usual: Shared | undefined
}

/** Each check once. */
function a11yOf(all: readonly Seen[], specimen: boolean): A11yCheck[] {
  const apcaSeen = new Map<string, A11yCheck>()
  for (const one of all) {
    for (const m of one.measured) {
      if (!m.apca || m.meant !== undefined) continue
      const key = `${m.apca.id}|${m.apca.at ?? ''}|${m.apca.status}|${m.apca.measured ?? ''}`
      if (!apcaSeen.has(key)) apcaSeen.set(key, m.apca)
    }
  }
  const semanticSeen = new Map<string, A11yCheck>()
  const failedSemanticIds = new Set<string>()
  if (!specimen) {
    for (const one of all) {
      for (const check of evaluateSemanticA11y(one.facts.a11y)) {
        if (check.status !== 'pass') failedSemanticIds.add(check.id)
        const key = `${check.id}|${check.at ?? ''}|${check.status}|${check.measured ?? ''}|${check.say}`
        if (!semanticSeen.has(key)) semanticSeen.set(key, check)
      }
    }
  }
  const semantic = [...semanticSeen.values()].filter(c => c.status !== 'pass' || !failedSemanticIds.has(c.id))
  return [...apcaSeen.values(), ...semantic]
}

/** `css` is what the foundation comes to. */
export function madeOf(job: Job, css: string, { composed, html: page, shown, glimpsed, left, dressed, drawn, styles, refused }: Leaf): Made {
  const { html, parts, foundation, specimen = false, brief } = job
  const all = [...shown.map(s => s.seen), ...glimpsed].sort((a, b) => a.frame.width - b.frame.width)
  // The pages that were counted were not read in the dark.
  const [widest] = shown.map(s => s.seen).toSorted((a, b) => Number(a.frame.dark) - Number(b.frame.dark) || b.frame.width - a.frame.width)
  const values: Values = foundation?.values ?? new Map(), carried = new Set(dressed.cuts.map(c => c.family.toLowerCase())), sources = [html, ...parts.map(p => p.html)]
  const isMeant = foundation?.read.definitions.some(d => d.name === SCREEN && d.because !== undefined)
  return {
    specimen, crowded: foundation ? sayCrowded(foundation, dressed.leads) : [],
    page, shown, parts: composed.parts,
    misplaced: composed.misplaced, vain: composed.vain, stilled: composed.stilled, missing: composed.missing,
    between: { measured: glimpsed.map(({ frame }) => frame), left, below: specimen || isMeant ? undefined : below(all.map(({ frame }) => frame), all[0]?.worn.rules.map(r => r.when) ?? []) },
    fonts: fontsIn(drawn, dressed.custom, carried, [css, ...sources].join('\n').toLowerCase()), carried: [...carried],
    lacking: dressed.lacking, unheld: dressed.unheld, unfetched: dressed.unfetched,
    stray: strays(styles, values),
    bounds: [...(foundation?.read.promises ?? []).flatMap(promise => hold([promise], values, specimen && !isJudged(promise) ? [] : all)), ...house(all)],
    unnamed: unnamed(sources.join('\n'), foundation?.read),
    // What a part is given is only in the page, and a part that stands nowhere is not in it.
    unused: foundation && !specimen ? unused([composed.drawn, ...parts.map(p => p.html)].join('\n'), foundation.read) : [],
    refused: [...new Set([...composed.outside.map(asWritten), ...refused])],
    a11y: a11yOf(all, specimen),
    briefFindings: !specimen && brief?.trim() ? checkBriefFidelity(composed.drawn, brief) : [],
    usual: widest && usualIn(widest, foundation?.read, specimen),
  }
}
