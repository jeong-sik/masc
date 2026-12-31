// What masc's browser has on `globalThis.ego` beside what ego lite has there.
/** The browser's own clipboard. */
export const OWN_CLIPBOARD = Symbol.for('masc-browser.clipboard')
/** What the numbers of its spaces belong to. masc reads it by this name (lib/browser_ego_peer.ml). */
export const OWN_NUMBERING = Symbol.for('masc-browser.numbering')
/** Says that a command begins or has ended, in a process that serves many. masc calls it by this name (assets/browser/ego-session.js). */
export const OWN_WORKING = Symbol.for('masc-browser.working')
