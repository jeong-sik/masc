// What masc's browser has on `globalThis.ego` beside what ego lite has there.
/** The browser's own clipboard. */
export const OWN_CLIPBOARD = Symbol.for('masc-browser.clipboard')
/** What the numbers of its spaces belong to. masc reads it by this name (lib/browser_ego_peer.ml). */
export const OWN_NUMBERING = Symbol.for('masc-browser.numbering')
/** Keeps a page to some hosts, by its target: a request for a document of another host is not sent. masc calls it by this name (lib/browser_ego_peer.ml). */
export const OWN_KEEPING = Symbol.for('masc-browser.keep-to-hosts')
/** The host that a page which is kept to some wanted to go to instead, or null. masc calls it by this name (lib/browser_ego_peer.ml). */
export const OWN_LEAVING = Symbol.for('masc-browser.left-for')
/** Settles once the browser has ended. The process that serves a connection's commands then leaves (assets/browser/ego-session.js). */
export const OWN_ENDED = Symbol.for('masc-browser.ended')
/** Says that a command begins or has ended, in a process that serves many. masc calls it by this name (assets/browser/ego-session.js). */
export const OWN_WORKING = Symbol.for('masc-browser.working')
