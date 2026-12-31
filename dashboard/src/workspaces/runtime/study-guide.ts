import { html } from '../../lib/html'
import type { PictureId } from '../../lib/picture-names'
import { useShellArtwork } from '../../lib/workspace-picture'
import './study-guide.css'

type Pose = 'invite' | 'ask' | 'answer' | 'skip' | 'waiting' | 'review' | 'done'

// A quiz reader stands apart from the Keeper portraits. Only the artwork
// changes here. Questions and grades always come from the installation.
function scene(look: PictureId) {
  switch (look) {
    case 'cult': return html`
      <circle cx="48" cy="26" r="21" stroke="var(--warn-fg)" strokeWidth="1.5" />
      <path stroke="var(--warn-fg)" d="M20 26h-8m10-11-6-4m60 15h8M74 15l6-4M31 6l2 4m32-4-2 4" />
      <path fill="var(--guide-leaf)" d="M29 41Q10 42 4 32q-3 12 6 17l-5-1q1 9 10 11l-4 1q4 9 17 6m39-25q19 1 25-9 3 12-6 17l5-1q-1 9-10 11l4 1q-4 9-17 6" />`
    case 'glass': return html`
      <path fill="var(--focus)" d="M42 54 23 9 5 30l5 31 28 18m16-25L73 9l18 21-5 31-28 18" />
      <path fill="var(--cta-bg)" d="M5 30l29 12-24 19zM91 30 62 42l24 19z" />
      <path fill="var(--info-fg)" d="m23 9-1 28 16 5zm50 0 1 28-16 5z" />`
    case 'btop': return html`
      <path stroke="var(--ok-fg)" strokeWidth="4" strokeLinecap="square" d="M19 23H6v37h12m59-37h13v37H78M11 14h12m6 0h3m40 0h12" />
      <path fill="var(--ok-fg)" stroke="none" d="M10 32h4v4h4v4h-4v4h-4v-4h4v-4h-4zM78 42h8v4h-8z" />`
    case 'machine': return html`
      <path stroke="var(--fg-2)" d="M14 41V23h10m58 17V18" />
      <circle cx="82" cy="16" r="5" fill="var(--err-fg)" />
      <rect x="7" y="40" width="82" height="23" rx="5" fill="var(--focus)" />
      <path d="M13 47h7m-7 8h7m56-8h7m-7 8h7" />`
    case 'ink': return html`
      <path stroke="var(--fg-1)" strokeWidth="5" d="M13 63C-7 39 18 6 57 12M70 15q24 10 19 36" />
      <path stroke="var(--fg-1)" d="M8 65C-8 27 27 2 66 9" />
      <path fill="var(--err-fg)" stroke="none" d="m75 23 14 2-2 14-14-2z" />
      <path stroke="var(--bg-1)" d="m81 27-1 7m-3-4 7 1" />`
    case 'news': return html`
      <path fill="var(--guide-leaf)" d="M6 18l22 5 6 41-21-3zm56 6 25-8-2 45-17 7z" />
      <path d="M12 27l11 3m-10 4 8 2m-7 5 6 1m50-13 10-4m-4 9 4-2m-4 9 3-1" />`
    case 'metro': return html`
      <path d="M4 54h12V21h14m36 0h14v33h12" stroke="var(--focus)" strokeWidth="7" />
      <g fill="var(--guide-leaf)">
        <circle cx="16" cy="42" r="6" /><circle cx="80" cy="34" r="6" />
        <circle cx="24" cy="21" r="5" /><circle cx="80" cy="54" r="5" />
      </g>`
    case 'stitch': return html`
      <path fill="var(--info-fg)" d="M29 33 11 14 3 42l25 21m39-30 18-19 8 28-25 21" />
      <path fill="var(--err-fg)" d="m11 14 1 27 17-8zm74 0-1 27-17-8z" />
      <path stroke="var(--bg-1)" strokeDasharray="2 4" d="M22 53 8 41l4-17m62 29 14-12-4-17" />`
    case 'najeon': return html`
      <path fill="var(--info-fg)" d="M34 50Q8 42 18 12q20 9 16 38m28 0q26-8 16-38-20 9-16 38" />
      <path fill="var(--ok-fg)" d="M28 60Q4 62 4 32q18 3 24 28m40 0q24 2 24-28-18 3-24 28" />
      <path stroke="var(--fg-1)" d="M21 20l8 20M75 20l-8 20M9 40l9 12m69-12-9 12" />`
    case 'city': return html`
      <path stroke="var(--focus)" fill="var(--bg-2)" d="M4 65V38h9V21h11v41m46-1V32h9V15h7v29h6v21" />
      <path stroke="var(--cta-bg)" d="M9 44v5m9-20v4m0 6v4m64-19v5m-5 10v6m9 6v6" />`
    case 'samguk': return html`
      <path stroke="var(--warn-fg)" d="M18 68V10m60 58V10" />
      <path fill="var(--err-fg)" d="M4 15h14v30H4l6-10-6-6z" />
      <path fill="var(--info-fg)" d="M92 15H78v30h14l-6-10 6-6z" />`
    case 'lodge': return html`
      <path d="M15 55C8 3 88 3 81 55" stroke="var(--cta-bg)" strokeWidth="6" />
      <rect x="8" y="42" width="80" height="24" rx="9" fill="var(--focus)" />
      <path d="M15 50v8m66-8v8" stroke="var(--bg-1)" />`
    case 'quiet': return html`
      <path fill="var(--ok-fg)" stroke="var(--fg-2)" strokeWidth="1.5" d="M26 47Q7 46 5 23q23 2 21 24m-1 11Q8 63 4 47q15-4 21 11M70 39q0-19 18-22 1 21-18 22" />`
    case 'dusk': return html`
      <path fill="var(--warn-fg)" stroke="none" d="M29 12a17 17 0 1 0 6 29Q13 34 29 12" />
      <path fill="var(--fg-1)" stroke="none" d="m76 9 3 8 8 3-8 3-3 8-3-8-8-3 8-3zm10 27 2 5 5 2-5 2-2 5-2-5-5-2 5-2z" />`
    case 'cloud': return html`
      <path stroke="var(--focus)" strokeWidth="2.5" opacity=".45" d="M8 58a40 40 0 0 1 80 0" />
      <rect x="6" y="42" width="22" height="14" rx="7" fill="var(--bg-2)" stroke="var(--focus)" strokeWidth="2" />
      <rect x="68" y="42" width="22" height="14" rx="7" fill="var(--bg-2)" stroke="var(--focus)" strokeWidth="2" />
      <circle cx="17" cy="24" r="5" fill="var(--focus)" stroke="none" />
      <circle cx="80" cy="26" r="4" fill="var(--ok-fg)" stroke="none" />
      <circle cx="72" cy="14" r="3.5" fill="var(--warn-fg)" stroke="none" />
      <circle cx="26" cy="13" r="3" fill="var(--err-fg)" stroke="none" />`
    case 'carbon': return html`
      <path stroke="var(--focus)" strokeWidth="2" opacity=".55" d="M10 60a38 38 0 0 1 76 0" />
      <rect x="5" y="40" width="24" height="16" rx="8" fill="var(--bg-3)" stroke="var(--focus)" strokeWidth="1.8" />
      <rect x="67" y="40" width="24" height="16" rx="8" fill="var(--bg-3)" stroke="var(--focus)" strokeWidth="1.8" />
      <path fill="var(--focus)" stroke="none" d="m77 10 2 7 7 2-7 2-2 7-2-7-7-2 7-2z" />
      <circle cx="18" cy="24" r="4.5" fill="var(--info-fg)" stroke="none" />
      <circle cx="28" cy="14" r="3.2" fill="var(--err-fg)" stroke="none" />
      <circle cx="14" cy="13" r="3" fill="var(--warn-fg)" stroke="none" />
      <circle cx="84" cy="29" r="3.5" fill="var(--ok-fg)" stroke="none" />`
  }
}

function wax(look: PictureId) {
  if (look === 'btop' || look === 'samguk') return html`
    <g strokeLinejoin="miter">
      <path fill="var(--guide-wax)" d="M20 38h6v-6h44v6h6v37h-6v6H26v-6h-6z" />
      <path fill="var(--guide-leaf)" d="M20 38h6v-6h44v6h6v6H58v-4H36v6h-6v-6H20z" />
      <path fill="var(--focus)" d="M44 32v-5h-6V17h5v-6h5V4h5v9h5v14h-5v5z" />
    </g>`
  return html`
    <rect x="21" y="32" width="54" height="50" rx=${look === 'machine' ? 5 : 12} fill="var(--guide-wax)" />
    <path fill="var(--guide-ink)" opacity=".12" stroke="none" d="M69 40v21q0 6-7 9H25l5 8h37l7-7V40z" />
    <path fill="var(--guide-leaf)" strokeWidth="2" d="M21 48q-6 0-3-10c5-13 52-13 59 0q3 8-4 7-5-6-8-4c-2 0 0 7-4 6s-1-8-6-7q-10 3-19 0c-6-2-1 7-6 7s-1-8-6-5z" />
    <path d="M48 35q-4-5 0-11" />
    <g className="study-flame">
      <path fill="var(--guide-flame)" d="M46 30C28 22 49 12 46 3c11 6 17 18 8 25q-4 3-8 2Z" />
      <path stroke="none" fill="var(--guide-leaf)" d="M47 28q-7-4 1-13 10 12-1 13" />
    </g>`
}

function expression(pose: Pose, pixel: boolean) {
  const eyes = pose === 'done' ? html`<path d="M31 56q5-9 10 0m14 0q5-9 10 0" />`
    : pose === 'answer' || pose === 'skip' ? html`<path d="M31 53q5 7 10 0m14 0q5 7 10 0" />`
    : html`<g fill="var(--guide-ink)" stroke="none">
        <rect x="32" y="49" width="7" height="10" rx=${pixel ? 0 : 4} />
        <rect x="57" y="49" width="7" height="10" rx=${pixel ? 0 : 4} />
        <path fill="white" d="M34 50h3v3h-3zm25 0h3v3h-3z" />
      </g>`
  return html`
    <g className="study-face">
      <path d="M28 61h5m30 0h5" stroke="var(--guide-blush)" strokeWidth="4" />
      ${eyes}
      ${pose === 'review' && html`<path d="M26 50h17v5a8.5 8.5 0 0 1-17 0zm27 0h17v5a8.5 8.5 0 0 1-17 0zm-10 4q5-3 10 0" strokeWidth="2" />`}
      ${pose === 'ask' || pose === 'invite'
        ? html`<ellipse className="study-mouth" cx="48" cy="61" rx="3" ry="4" fill="var(--guide-ink)" />`
        : pose === 'waiting' || pose === 'skip'
          ? html`<path d="M45 62h6" />`
          : html`<path d="M43 60q5 7 10 0" />`}
    </g>`
}

export function StudyLandscape() {
  const artwork = useShellArtwork()
  return artwork && html`<span className="study-landscape" data-illustration=${artwork} aria-hidden="true"></span>`
}

// The invitation and the open question coexist. No ids, live regions,
// interactive children or per-frame React state are needed by the drawing.
export function StudyGuide({ pose }: { pose: Pose }) {
  const artwork = useShellArtwork()
  if (!artwork) return null
  const pixel = artwork === 'btop' || artwork === 'samguk'
  return html`
    <svg className="study-guide" data-pose=${pose} data-picture=${artwork} aria-hidden="true" focusable="false"
      viewBox="0 0 96 96" fill="none" stroke="var(--guide-ink)" strokeWidth="3" strokeLinecap="round" strokeLinejoin="round">
      ${scene(artwork)}
      ${wax(artwork)}
      ${expression(pose, pixel)}
      <path fill="var(--focus)" d="M12 71Q28 66 48 76q20-10 36-5l-3 20q-16-3-33 2-17-5-33-2Z" />
      <path fill="var(--guide-leaf)" strokeWidth="2" d="M18 67q15-2 30 7 15-9 30-7l-2 18q-14-2-28 5-14-7-28-5ZM48 74v15" />
      <path strokeWidth="2" d="M27 73q8 0 14 4m-13 1q6 0 10 3m31-8q-8 0-14 4" />
      <path fill="var(--guide-wax)" d="M13 71c-10 6-2 18 6 13s0-17-6-13" />
      <path className="study-hand" fill="var(--guide-wax)" d="M82 71c11 2 7 18-2 14s-6-15 2-14" />
      ${pose === 'done' && html`<path fill="var(--warn-fg)" strokeWidth="1.5" d="m14 6 3 8 8 3-8 3-3 9-3-9-8-3 8-3zm65 29 3 8 8 3-8 3-3 9-3-9-8-3 8-3z" />`}
      ${pose === 'waiting' && html`<path stroke="var(--fg-1)" strokeWidth="5" d="M69 10h.1m9 0h.1m9 0h.1" />`}
    </svg>`
}
