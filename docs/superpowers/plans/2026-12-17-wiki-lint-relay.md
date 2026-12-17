# Wiki Lint and Relay Read Consolidation Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Make Wiki diagnostics consistent across Dashboard and TUI, and remove the two measured duplicate GraphQL reads by sharing one index response and one `WikiLint` schema type.

**Architecture:** Keep `unsupported_link` informational as the lint contract specifies, and classify similar-title candidates as candidates rather than warnings. Unify `wikiIndex.lint` and `wikiLint` on the existing `WikiLint` GraphQL object, then consume the expanded index through one exported read used by the Wiki tab and Markdown embed hydration. Preserve `wikiPage(slug:)` for the selected page body.

**Tech Stack:** OCaml 5.5, GraphQL, TypeScript, React 19, Relay 21, Vitest, Alcotest.

**Spec:** `docs/guides/wiki-lint.md`; `docs/constitution.xml`; live CDP evidence and the requested behavior recorded in this session and the PR body.

## Global Constraints

- `unsupported_link` is “Reported, not judged”; unknown future lint kinds default to warning rather than being hidden.
- Preserve every finding in the full Lint view and keep existing TUI/REST field names compatible.
- Do not add frontend dependencies or perform local Dune builds. Use focused Dashboard checks and current-head source review; CI runs on the PR head.
- TUI tests cover decisions and payloads, not screen wording, layout, row order, or PTY output.
- Preserve unrelated work in `test/test_dos_addon_worker.ml` and existing untracked files.
- Execution is inline in this session under auto permission mode, followed by an independent read-only review and a Native Stack PR.

## Review Focus

- Candidate-only Lint: show the candidates without the contradictory green “Lint 경고가 없습니다” notice (Task 1 test).
- Unknown lint kind: retain a warning badge and its wire name (Tasks 1 and 3 tests).
- Candidate pairs and orphans: retain all details while sharing the unified `WikiLint` fields (Task 2 test).
- Existing cached index: opening Lint or hydrating embeds must not issue another index request (Task 3 tests).
- Information-only TUI tally: use an informational indicator while confirmed warnings retain the warning indicator (Task 4 test).

---

### Task 1: Dashboard diagnostic severity and candidate-only state

**Files:**
- Modify: `dashboard/src/workspaces/knowledge/wiki-lint-kind.ts`
- Modify: `dashboard/src/workspaces/knowledge/wiki-tab.ts`
- Test: `dashboard/src/workspaces/knowledge/wiki-lint-kind.test.ts`
- Test: `dashboard/src/workspaces/knowledge/knowledge.test.ts`

**Interfaces:**
- Produces: `wikiLintKindTone(kind: string): 'info' | 'warn'` and `wikiLintCountTone(key: string): 'info' | 'warn'`.
- `unsupported_link` and `duplicate_title_candidates` are informational; other and unknown kinds are warnings.

- [ ] **Step 1: Write failing tests**
  - Assert the two informational mappings, warning mappings, and unknown-kind fallback.
  - Mount full Lint with three `near_duplicate_title` pairs and one `UNSUPPORTED_LINK` plus one `BROKEN_LINK`; assert info/warn classes on count chips, the candidate notice, and finding badges.
  - Mount candidate-only Lint; assert the info notice exists and `Lint 경고가 없습니다` is absent.
- [ ] **Step 2: Verify the new tests fail** with `pnpm --dir dashboard test src/workspaces/knowledge/wiki-lint-kind.test.ts src/workspaces/knowledge/knowledge.test.ts`.
- [ ] **Step 3: Implement the tone functions and use them** for count chips and finding badges. Render the duplicate notice as info and the green empty notice only when both findings and duplicate candidates are empty.
- [ ] **Step 4: Re-run Task 1 tests** and confirm PASS.

### Task 2: One `WikiLint` GraphQL object for both read paths

**Files:**
- Modify: `lib/wiki_lint_page.ml`, `lib/wiki_lint_page.mli`
- Modify: `lib/wiki_index_page.ml`, `lib/wiki_index_page.mli`
- Modify: `lib/graphql_api.ml`
- Modify: `schema.graphql`
- Test: `test/test_graphql_api.ml`

**Interfaces:**
- `WikiIndex.lint` becomes `WikiLint!` and `WikiIndexLint` disappears.
- `WikiLint` gains `totalFindings: Int!` and `orphans: [String!]!` while retaining its existing fields.
- `Wiki_lint_page.orphans_of_findings : Wiki_lint.finding list -> string list` is the shared projection.

- [ ] **Step 1: Write a failing GraphQL contract test** that queries both `wikiIndex { lint { __typename totalFindings orphans ... } }` and `wikiLint { __typename totalFindings orphans ... }`; assert both typenames are `WikiLint`, totals match, and `WikiIndexLint` is absent from introspection.
- [ ] **Step 2: Note the expected source-test failure**; run only lightweight source checks locally because local Dune builds are forbidden.
- [ ] **Step 3: Unify the types** by making `Wiki_index_page.t.lint` a `Wiki_lint_page.t`, removing the duplicate GraphQL object, and projecting totals/orphans from findings. Update `.mli` files before their implementations and preserve existing JSON output fields.
- [ ] **Step 4: Regenerate/validate consumers** with `pnpm --dir dashboard relay` and confirm the SDL and generated operations compile; run `git diff --check`.

### Task 3: Share the expanded index read and remove duplicate operations

**Files:**
- Create: `dashboard/src/api/wiki.ts`
- Modify: `dashboard/src/workspaces/knowledge/types.ts`
- Modify: `dashboard/src/workspaces/knowledge/wiki-tab.ts`
- Modify: `dashboard/src/components/common/markdown-embed-runtime.ts`
- Test: `dashboard/src/workspaces/knowledge/wiki-tab.test.ts`
- Test: `dashboard/src/workspaces/knowledge/knowledge.test.ts`
- Test: `dashboard/src/components/common/markdown-renderer.test.ts`
- Generated: `dashboard/src/__generated__/WikiTabIndexQuery.graphql.ts` and removal of obsolete `WikiTabLintQuery` / `MarkdownEmbedRuntimeWikiIndexQuery` artifacts.

**Interfaces:**
- `readWikiIndex(reason: 'mount' | 'manual'): Promise<Observed<WikiIndexData>>` owns the shared `kn:wiki:index` cache entry and expanded `WikiTabIndexQuery`.
- `WikiIndexData.lint` supplies all fields used by full Lint. `WikiTab` calls the same read for index refreshes, and embed hydration calls it for page metadata.
- `WikiTabLintQuery` and `MarkdownEmbedRuntimeWikiIndexQuery` disappear. Selected-page bodies still use `WikiTabPageQuery`.

- [ ] **Step 1: Write failing consumer tests** proving a fresh cached index lets the Lint view open without a second operation, and embed hydration reuses `WikiTabIndexQuery` without `MarkdownEmbedRuntimeWikiIndexQuery`. Update fixtures to contain complete lint fields.
- [ ] **Step 2: Run the focused tests** and confirm the old duplicate-operation behavior fails.
- [ ] **Step 3: Move the expanded index query/mapping into `api/wiki.ts`**, consume its lint projection in `WikiTab`, and replace the embed-specific operation/cache key with `readWikiIndex`. Do not invent defaults for fields that were not queried; remove unused frontend fields instead.
- [ ] **Step 4: Run Relay generation and focused tests** with `pnpm --dir dashboard relay` and `pnpm --dir dashboard test src/workspaces/knowledge/wiki-tab.test.ts src/workspaces/knowledge/knowledge.test.ts src/components/common/markdown-renderer.test.ts`; confirm PASS and obsolete artifacts are gone.

### Task 4: Apply the same informational classification to the TUI

**Files:**
- Modify: `lib/masc_tui/protocol/wire_knowledge.ml`, `lib/masc_tui/protocol/wire_knowledge.mli`
- Modify: `lib/masc_tui/screens_domain/screen_knowledge.ml`
- Test: `test/masc_tui_v2/protocol_net/test_protocol_net.ml`

**Interfaces:**
- `Wire_knowledge.wiki_lint_kind_is_informational` is true for `Unsupported_link` and `Orphan_unconfirmed`.
- `wiki_lint_tally.informational` counts those findings; duplicate-title candidates stay in their existing field and are informational in the header decision.

- [ ] **Step 1: Extend the tally test** with unsupported/orphan-unconfirmed counts and assert `informational` while confirmed broken/other counts remain separate.
- [ ] **Step 2: Record that the local Dune test is not run** under the execution protocol; review the exact decision and all exhaustive matches.
- [ ] **Step 3: Implement the shared predicate and tally field**. Use an informational tone/glyph for per-page informational findings and do not show a warning-only indicator when the tally contains only informational findings or duplicate candidates.
- [ ] **Step 4: Run lightweight source checks** and confirm no UI-layout test was introduced.

### Task 5: Verification and Native Stack PR

**Files:**
- Add: `changelog.d/<PR-number>.md`
- PR body: exact scope, network-before/after operations, test results, screenshot evidence, and remaining unverified OCaml checks.

- [ ] **Step 1: Run Dashboard verification** with focused tests, `typecheck`, `relay:check`, `check:unreached`, ESLint on changed TS files, and `build`.
- [ ] **Step 2: Verify the real browser flow** on Vite: `study-rocq` shows one warning plus one info line; full Lint shows info/warn classes correctly; `embed-check-2026-11-28` renders four cards. Capture CDP operations and confirm no `WikiTabLintQuery` or `MarkdownEmbedRuntimeWikiIndexQuery`.
- [ ] **Step 3: Obtain independent read-only review**, address Critical/Important findings, and run `git diff --check` plus `git status`.
- [ ] **Step 4: Create one Native Stack PR with `gh stack`**, add its changelog entry and evidence, and report the URL, exact head, checks run, and any CI/OCaml verification still pending. Do not watch or poll CI.
