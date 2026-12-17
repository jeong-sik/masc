import globals from 'globals'
import reactHooks from 'eslint-plugin-react-hooks'
import tseslint from 'typescript-eslint'

const TARGET_FILES = [
  'src/api/dashboard-runtime.ts',
  'src/components/common/feedback-state.ts',
  'src/lib/async-state.ts',
  'src/components/common/normalize.ts',
  'src/schemas/sse.ts',
]

const TEST_FILES = [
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

// A route path is spelled in src/routes/paths.ts and nowhere else: a link
// takes it from ROUTE or a builder there. Tests keep their own spelling,
// which is how they pin the paths the code builds.
const ROUTE_PATH_LITERAL = String.raw`/^\/(account|infra|keepers|knowledge|pulse|runtime|settings|work)(\/|\?|#|$)/`
const ROUTE_PATH_MESSAGE =
  'Take the route path from src/routes/paths.ts (ROUTE, keeperPath, entityPath) instead of spelling it here.'

export default tseslint.config(
  {
    ignores: ['dist/**', 'coverage/**', 'src/__generated__/**'],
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
    files: ['src/**/*.{ts,tsx}'],
    ignores: ['src/routes/**', 'src/**/*.test.{ts,tsx}'],
    languageOptions: {
      parser: tseslint.parser,
    },
    rules: {
      'no-restricted-syntax': ['error',
        { selector: `Literal[value=${ROUTE_PATH_LITERAL}]`, message: ROUTE_PATH_MESSAGE },
        {
          selector: `TemplateLiteral > TemplateElement:first-child[value.raw=${ROUTE_PATH_LITERAL}]`,
          message: ROUTE_PATH_MESSAGE,
        },
      ],
    },
  },
  // app.ts and the parts of the shell drawn beside main (top bar, nav rail, mobile nav) sit outside the
  // screen WorkspaceHost keeps on display, so they may read the address of the moment. Screens use other
  // shell modules (icons, shell-state), so the rule covers the rest of shell/.
  {
    files: ['src/**/*.{ts,tsx}'],
    ignores: [
      'src/app.ts',
      'src/shell/top-bar.ts',
      'src/shell/nav-rail.ts',
      'src/shell/mobile-nav.ts',
      'src/routes/**',
      'src/**/*.test.{ts,tsx}',
      'src/test-support/**',
    ],
    languageOptions: {
      parser: tseslint.parser,
    },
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
