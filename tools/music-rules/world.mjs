
// OCaml's runtime listens for errors on the global object. In WebKit's audio
// thread that object has addEventListener and refuses the call, and nobody is
// told that the module stopped there. The rules get a world without it.
const world = Object.create(globalThis, { addEventListener: {}, process: {} })
musicRulesIn(world)
export const musicRules = world.musicRules
