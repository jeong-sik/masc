import { defineConfig } from 'oxlint'

const SOURCE_FILES = ['src/**/*.{ts,tsx}']
// A `.test-fixture` file holds what several test files share.
const TEST_FILES = ['src/**/*.test.{ts,tsx}', 'src/**/*.test-fixture.{ts,tsx}']

// The files that also take the hook, import and promise rules.
const TARGET_FILES = [
  'src/api/dashboard-runtime.ts',
  'src/components/common/feedback-state.ts',
  'src/lib/async-state.ts',
  'src/components/common/normalize.ts',
  'src/schemas/sse.ts',
]

const TARGET_TEST_FILES = [
  'src/dashboard-bundle-preload.test.ts',
  'src/lib/async-state.test.ts',
  'src/schemas/sse.test.ts',
]

// Shrink-only migration allowlist. Every other dashboard TypeScript file is
// forbidden from importing Valibot; remove a path in the same PR that moves
// that boundary to Effect Schema.
const LEGACY_VALIBOT_FILES = [
  'src/api/schemas/drift-error.test.ts',
  'src/api/schemas/drift-error.ts',
  'src/api/schemas/gate-connectors.ts',
  'src/api/schemas/operator-action.ts',
  'src/api/schemas/runtime-resolved.ts',
]

export default defineConfig({
  // Only the rules named below run: the default category is off, and the plugin list replaces the
  // default plugins.
  plugins: ['typescript', 'react'],
  categories: { correctness: 'off' },
  // no-floating-promises and the no-unsafe rules read types (oxlint-tsgolint). A disable comment that
  // silences nothing fails the lint; oxlint takes this option only here, so it covers every file.
  options: { typeAware: true, reportUnusedDisableDirectives: 'error' },
  ignorePatterns: ['src/__generated__/**'],
  overrides: [
    {
      files: SOURCE_FILES,
      excludeFiles: LEGACY_VALIBOT_FILES,
      rules: {
        'no-restricted-imports': ['error', {
          paths: [{ name: 'valibot', message: 'New and migrated boundaries use Effect Schema only.' }],
        }],
      },
    },
    // A route path is spelled in src/routes/paths.ts and nowhere else (lint/route-path-literal.ts).
    {
      files: SOURCE_FILES,
      excludeFiles: ['src/routes/**', ...TEST_FILES],
      jsPlugins: ['./lint/route-path-literal.ts'],
      rules: { 'masc-dashboard/route-path-literal': 'error' },
    },
    // A patchbay jack is written and split in one file (lint/patchbay-jack-literal.ts).
    {
      files: SOURCE_FILES,
      excludeFiles: ['src/lib/patchbay-address.ts', ...TEST_FILES],
      jsPlugins: ['./lint/patchbay-jack-literal.ts'],
      rules: { 'masc-dashboard-patchbay/jack-literal': 'error' },
    },
    // app.ts and the parts of the shell drawn beside main (top bar, nav rail, mobile nav) sit outside the
    // screen WorkspaceHost keeps on display, so they may read the address of the moment. Screens use other
    // shell modules (icons, shell-state), so the rule covers the rest of shell/.
    {
      files: SOURCE_FILES,
      excludeFiles: [
        'src/app.ts',
        'src/shell/top-bar.ts',
        'src/shell/nav-rail.ts',
        'src/shell/mobile-nav.ts',
        'src/routes/**',
        ...TEST_FILES,
        'src/test-support/**',
      ],
      rules: {
        'no-restricted-properties': ['error', {
          object: 'currentRoute',
          property: 'value',
          message: 'A screen draws from WorkspaceViewProps.route, so a screen kept on display during a move keeps its own address. A handler that needs the address of the moment reads currentRoute.peek().',
        }],
      },
    },
    {
      files: TARGET_FILES,
      rules: {
        'no-nested-ternary': 'error',
        'react/rules-of-hooks': 'error',
        'react/exhaustive-deps': 'error',
        'typescript/consistent-type-imports': 'error',
        'typescript/no-floating-promises': 'error',
      },
    },
    {
      files: ['src/components/common/normalize.ts'],
      rules: {
        'typescript/no-unsafe-assignment': 'error',
        'typescript/no-unsafe-member-access': 'error',
      },
    },
    {
      files: TARGET_TEST_FILES,
      rules: {
        'typescript/consistent-type-imports': 'error',
      },
    },
  ],
})
