import { configDefaults, defineConfig } from 'vitest/config'
import { dashboardFiles } from './dev/dashboard-files'
import { dashboardRelayPlugin } from './dev/relay-plugin'
import { remoteMcpPlugin } from './dev/remote-mcp'
import { withoutSoundProgramPlugin } from './dev/sound-program-plugin'

export default defineConfig({
  server: { fs: dashboardFiles },
  plugins: [dashboardRelayPlugin(), remoteMcpPlugin(), withoutSoundProgramPlugin()],
  // vite.config.ts defines both from what the build reads; tests have no
  // source identity and no bundle, so they send document texts.
  define: { __MASC_SOURCE_IDENTITY__: 'null', __MASC_DASHBOARD_BUNDLE_HASH__: 'null' },
  test: {
    environment: 'happy-dom',
    include: ['src/**/*.test.{ts,mjs}', 'design-system/**/*.test.ts'],
    globals: true,
    // `vitest related` follows imports, and no test imports these two. A change to either can change any package a test
    // runs on, so it runs every test, as a changed package.json does.
    forceRerunTriggers: [...configDefaults.forceRerunTriggers, '**/pnpm-lock.yaml', '**/pnpm-workspace.yaml'],
    setupFiles: ['./vitest-setup.ts'],
    // Vitest replaces every CSS import with an empty string unless it matches
    // css.include, and that covers `?raw` imports too. The artifact foundation
    // reads its stylesheet text with `?raw`, so its folder keeps the real text.
    css: { include: [/\/src\/lib\/artifact-foundation\/[^/]+\.css/] },
    // vitest's default is 5000, which nobody chose for this suite. The full
    // parallel run spends most of its time standing up per-file environments:
    // measured 2026-09-10 over three runs, wall clock 164-183s against an
    // environment sum of 720-853s across workers. A test whose own work is
    // milliseconds can therefore wait seconds for its worker, and the default
    // deadline counts that wait. Five of seven failures in one such run were
    // "timed out in 5000ms" in five different files, and the files change from
    // run to run, so the deadline is the bound being hit rather than any one
    // test being slow (#35032).
    //
    // 20s is four times the observed need and still bounds a genuine hang at
    // one-sixth of the suite's wall clock.
    testTimeout: 20_000,
  },
})
