// Files that the engine reads beside its code. The bundle that travels inside
// masc has them in its own folder and replaces this module.
export const subsetter = new URL(import.meta.resolve('harfbuzzjs/dist/harfbuzz-subset.wasm'))
