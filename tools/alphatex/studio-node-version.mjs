// The packaged programs are built for this Node.js. An older one can fail while
// it loads them, before they can answer. So each program starts in a small file
// that looks at the version, and loads the rest only when it is new enough.
const needed = 22

export const refusal = Number.parseInt(process.versions.node, 10) < needed
  ? { code: 'unavailable', message: `Music Studio needs Node.js ${needed} or newer. The one on PATH is ${process.versions.node}.` }
  : null
