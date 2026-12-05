import globals from 'globals'
import reactHooks from 'eslint-plugin-react-hooks'
import tseslint from 'typescript-eslint'

const TARGET_FILES = [
  'src/accounts/console.ts',
  'src/accounts/main.ts',
  'src/accounts/wire.ts',
  'src/api/dashboard-runtime.ts',
  'src/components/common/feedback-state.ts',
  'src/lib/async-state.ts',
  'src/components/common/normalize.ts',
  'src/schemas/sse.ts',
]

const TEST_FILES = [
  'src/accounts/console.test.ts',
  'src/accounts/wire.test.ts',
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
  'src/api/schemas/runtime-defaults.ts',
  'src/api/schemas/runtime-resolved.ts',
]

export default tseslint.config(
  {
    ignores: ['dist/**', 'coverage/**'],
  },
  {
    files: ['src/**/*.{ts,tsx}'],
    ignores: LEGACY_VALIBOT_FILES,
    linterOptions: {
      // This policy-only pass reaches files outside the typed lint target.
      // Their unrelated inline directives remain owned by their normal lint
      // migration; typed target files restore unused-directive reporting.
      reportUnusedDisableDirectives: false,
    },
    languageOptions: {
      parser: tseslint.parser,
    },
    plugins: {
      '@typescript-eslint': tseslint.plugin,
      'react-hooks': reactHooks,
    },
    rules: {
      'no-restricted-imports': ['error', {
        paths: [
          {
            name: 'valibot',
            message: 'New and migrated boundaries use Effect Schema only.',
          },
        ],
      }],
    },
  },
  {
    files: TARGET_FILES,
    linterOptions: {
      reportUnusedDisableDirectives: true,
    },
    languageOptions: {
      parser: tseslint.parser,
      globals: {
        ...globals.browser,
        ...globals.node,
      },
      parserOptions: {
        projectService: true,
        tsconfigRootDir: import.meta.dirname,
      },
    },
    plugins: {
      '@typescript-eslint': tseslint.plugin,
      'react-hooks': reactHooks,
    },
    rules: {
      'no-nested-ternary': 'error',
      'react-hooks/rules-of-hooks': 'error',
      'react-hooks/exhaustive-deps': 'error',
      '@typescript-eslint/consistent-type-imports': 'error',
      '@typescript-eslint/no-floating-promises': 'error',
    },
  },
  {
    files: [
      'src/components/common/normalize.ts',
    ],
    rules: {
      '@typescript-eslint/no-unsafe-assignment': 'error',
      '@typescript-eslint/no-unsafe-member-access': 'error',
    },
  },
  {
    files: TEST_FILES,
    linterOptions: {
      reportUnusedDisableDirectives: true,
    },
    languageOptions: {
      parser: tseslint.parser,
      globals: {
        ...globals.browser,
        ...globals.node,
      },
      parserOptions: {
        projectService: true,
        tsconfigRootDir: import.meta.dirname,
      },
    },
    plugins: {
      '@typescript-eslint': tseslint.plugin,
    },
    rules: {
      '@typescript-eslint/consistent-type-imports': 'error',
      '@typescript-eslint/no-floating-promises': 'off',
      '@typescript-eslint/no-unsafe-assignment': 'off',
      '@typescript-eslint/no-unsafe-member-access': 'off',
    },
  },
)
