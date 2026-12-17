# Wiki Relay Best Practices Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Wiki의 목록·상세·검색·임베드·저장을 canonical Node, fragment, Connection, preload query, batch read와 typed mutation으로 전면 전환한다.

**Architecture:** OCaml GraphQL은 `WikiPage` Node와 중첩 detail, keyset Connection, canonical search reference를 제공한다. Dashboard는 Relay Store를 SSOT로 하는 fragment 컴포넌트로 나누고, REST와 GraphQL 저장은 하나의 CAS 저장 서비스를 공유한다. 네 개의 Native Stack PR로 분리해 서버 계약, 목록, 나머지 읽기, 저장을 순차 적용한다.

**Tech Stack:** OCaml 5.5, `ocaml-graphql`, ATD/atdgen, TypeScript, React 19, Relay 21.0.1, Vitest, Vite.

**Spec:** `docs/superpowers/specs/2026-12-17-wiki-relay-best-practices-design.md`

## Global Constraints

- `react-relay`, `relay-runtime`, `relay-compiler`는 21.0.1이며 새 의존성을 추가하지 않는다.
- `main` 기반 4-layer Native Stack을 `gh stack`으로 유지하고 한 번에 최상단 PR로 통합한다. 브랜치에 `main`을 merge하지 않는다.
- 외부 coding session에서 로컬 Dune build/test를 실행하지 않는다. OCaml 검증은 exact-head targeted CI와 독립 source review로 남긴다.
- 기존 Wiki Lint 정보/경고 분류, 문서 탭·초안, CAS recovery, RBAC, REST API, SSE와 미디어 lazy loading을 유지한다.
- GraphQL/TypeScript 상태와 오류는 닫힌 union으로 처리하고 unknown enum을 임의 기본값으로 바꾸지 않는다.
- 생성한 증거·스크린샷은 `artifacts/`에 두고 커밋하지 않는다. 각 PR에는 실제 번호의 `changelog.d/<PR>.md`를 추가한다.

## Review Focus

- 필터된 Connection과 cursor: Task 1에서 네 정렬·필터 조합, `totalCount`, anchor 삭제, forward/backward page를 검증한다.
- 부분 Relay Store와 epoch: Task 2·3에서 cache hit/miss, stale query disposal, ErrorBoundary retry, epoch 변경을 검증한다.
- 빈·중복·없는 embed slug: Task 3에서 입력 순서, dedupe, `null` 매핑, 한 번의 batch 요청을 검증한다.
- CAS와 동시 편집: Task 4에서 원래 revision/sha 보존, conflict 최신본, retry, 성공 후 상세 0회 재조회를 검증한다.
- 저장 부분 실패와 권한: Task 1·4에서 읽기 불가 페이지, GET mutation 거부, validation/unavailable과 기존 REST 상태 코드를 검증한다.

---

### Task 1: Canonical Wiki Node, Connection, Search and TUI Contract

**Files:**
- Modify: `lib/graphql_api.ml`, `lib/graphql_api.mli`, `schema.graphql`
- Modify: `lib/wiki_index_page.ml`, `lib/wiki_index_page.mli`
- Modify: `lib/wiki_search.ml`, `lib/wiki_search.mli`
- Modify: `lib/masc_tui/protocol/wiki_index_graphql/wiki_index_graphql.atd`
- Modify: `lib/masc_tui/protocol/wiki_page_graphql/wiki_page_graphql.atd`
- Modify: generated `lib/masc_tui/protocol/wiki_*_graphql/*_query.ml(i)`
- Modify: `lib/masc_tui/protocol/wire_knowledge.ml`
- Test: `test/test_graphql_api.ml`, `test/masc_tui_v2/protocol_net/test_protocol_net.ml`, `test/masc_tui_v2/protocol_net/test_server_wire_roundtrip.ml`
- Create: `changelog.d/<Task-1-PR-number>.md`

**Interfaces:**
- `Wiki_index_page.of_analysis : base_path:string -> ?tag:string -> ?source:Wiki_page.wiki_source -> ?sort:sort_order -> Wiki_lint_page.analysis -> t`
- `Wiki_index_page.select_pages : ?tag:string -> ?source:Wiki_page.wiki_source -> ?sort:sort_order -> page_row list -> page_row list`
- `Wiki_search.search_loaded : ?limit:int -> query:string -> Wiki_pages.loaded_page list -> (t, error) result`
- GraphQL: `WikiPage implements Node`, `WikiPage.detail`, `WikiPageConnection`, `WikiIndex.pages(first/after/last/before/sort/tag/source)`, `wikiPages(slugs)`, `WikiSearchHit.page`.
- Removes: `WikiPageSummary`, direct page metadata fields on `WikiSearchHit`, direct body/link fields on `WikiPage`.

- [ ] **Step 1: Add failing server and TUI contract tests**

Add GraphQL execution cases that create at least `alpha`, `beta`, `gamma` with different dates, tags, sources and backlink counts. Assert:
- `wikiIndex.pages(first: 2, sort: UPDATED)` returns exactly two edges, filtered `totalCount`, `hasNextPage` and an opaque cursor; `after` returns the remaining row without duplication.
- `TITLE`, `RANK`, case-insensitive `tag`, exact `source`, `last/before`, invalid cursor and an evicted cursor anchor preserve deterministic keyset behavior.
- `tags`/`sources` count all readable pages while the Connection is filtered.
- `node(id)` and `wikiPage(slug)` expose the same `id`, typename and common fields; `wikiPages(slugs: ["beta", "missing", "alpha"])` returns `[beta, null, alpha]`.
- `wikiSearch.results { page { id slug } score matchTier }` returns a canonical page and performs no per-hit resolver read.
- `detail` contains body, links, embeds and findings; `__type(name: "WikiPageSummary")` is null and malformed/other-type Node IDs return null.

Update TUI protocol fixtures to `pages { edges { node { ... } } }` and `detail { ... }`, preserving the decoded domain rows.

- [ ] **Step 2: Verify the new tests have no implementation to pass**

Run only source-level checks available to this session: `python3 scripts/gen_tui_graphql_query.py --check` must report the not-yet-generated Connection/detail drift. Record the expected new GraphQL test names for the exact-head CI run; do not run Dune locally.

- [ ] **Step 3: Implement shared analysis and canonical GraphQL reads**

Refactor `Wiki_index_page.read` through `of_analysis`, expose the pure row selector, and add `Wiki_search.search_loaded` while retaining `Wiki_search.search` for REST. Build `wiki_page_view` from either an index row or detail page so common fields and the global ID are identical. Resolve `detail` only when selected.

Use the existing `Graphql_relay_connection.slice_by_key` and `make_connection_typ`; include the sort key and slug in each cursor. Add `Wiki_page_node` to every exhaustive Node authorization/refetch branch. Use one index analysis for `wikiPages`, and one shared analysis for search hits and their page rows.

- [ ] **Step 4: Regenerate SDL and TUI read models**

Update `schema.graphql` to the actual `Graphql_api.sdl()` shape and the two TUI ATD files. Run `python3 scripts/gen_tui_graphql_query.py`, then adjust `decode_wiki_index` and `decode_wiki_page` to unwrap `edges[].node` and `detail` without weakening existing validation.

- [ ] **Step 5: Verify Task 1**

Run:
```bash
python3 scripts/gen_tui_graphql_query.py --check
git diff --check
```
Request targeted CI for `test/test_graphql_api` and `test/masc_tui_v2/protocol_net/test_protocol_net` on the exact head. Expected: all listed Node/Connection/search cases and SDL byte parity pass; no local build is claimed.

- [ ] **Step 6: Commit and open the bottom PR**

```bash
git add lib/graphql_api.ml lib/graphql_api.mli lib/wiki_index_page.ml lib/wiki_index_page.mli lib/wiki_search.ml lib/wiki_search.mli lib/masc_tui/protocol test/test_graphql_api.ml test/masc_tui_v2/protocol_net schema.graphql changelog.d docs/superpowers
 git commit -m "feat(graphql): canonical Wiki Node와 Connection을 제공해요"
```
Open with `gh stack submit` as a draft, add the assigned changelog number, and link the architecture issue.

### Task 2: Fragment-driven Index, Lint and Relay Live Refresh

**Files:**
- Create: `dashboard/src/workspaces/knowledge/wiki-page-list.ts`
- Create: `dashboard/src/workspaces/knowledge/wiki-lint-panel.ts`
- Create: `dashboard/src/workspaces/knowledge/wiki-relay.ts`
- Modify: `dashboard/src/workspaces/knowledge/wiki-tab.ts`, `dashboard/src/api/wiki.ts`, `dashboard/src/workspaces/knowledge/types.ts`
- Modify: `dashboard/src/core/relay-environment.ts` only if a shared refresh helper is required
- Test: create `dashboard/src/workspaces/knowledge/wiki-tab-relay.test.ts`; update `wiki-tab.test.ts`, `knowledge.test.ts`
- Regenerate: `dashboard/src/__generated__/`
- Create: `changelog.d/<Task-2-PR-number>.md`

**Interfaces:**
- `WikiPageList_query` on `Query` with `@refetchable(queryName: "WikiPageListPaginationQuery")`, `count/cursor/sort/tag/source` arguments and `@connection(filters: ["sort", "tag", "source"])`.
- `WikiPageRow_page`, `WikiLintPanel_lint`, `WikiTabIndexQuery`, `WikiTabLintQuery` compose generated `$key` types.
- `refreshWikiQueries(reason: "manual" | "sse" | "resync")` coalesces mounted index/Lint network reads and retains the current rendered data.

- [ ] **Step 1: Add failing fragment, pagination and refresh tests**

Test 50 initial rows plus `loadNext(25)`, filtered `totalCount`, server-side title/updated/rank refetch and unchanged global facets. Assert old `WikiTabIndexQuery` full-list DTO mapping is absent and no client filter slices only loaded rows.

Add store-or-network reuse, network refresh with existing content retained, ErrorBoundary retry, epoch reset, and one refresh for a chunk containing repeated `wiki`/`wiki_updated` frames. Include a missing index response and failed refresh.

- [ ] **Step 2: Run the focused test to verify failure**

Run `pnpm --dir dashboard test -- src/workspaces/knowledge/wiki-tab-relay.test.ts`. Expected: FAIL on missing `WikiPageList_query`, Connection fields and refresh behavior.

- [ ] **Step 3: Implement colocated fragments and paginated components**

Move index field ownership into `wiki-page-list.ts` and `wiki-lint-panel.ts`. Compose the root query from fragments and read only through `usePreloadedQuery`, `useFragment`, `usePaginationFragment` and generated `$key` types. Remove `WikiIndexData`/`WikiPageSummary` DTO conversion from the read path.

Use `useQueryLoader` and `store-or-network`; use network read followed by `store-only` for manual/SSE refresh. Wrap `loadNext` and refetch in `startTransition`, dispose replaced query references, and put recoverable ErrorBoundary + Suspense around each read region. Subscribe to `subscribeObserverFrames` and `subscribeObserverResync` only while mounted.

- [ ] **Step 4: Generate artifacts and verify Task 2**

Run:
```bash
pnpm --dir dashboard relay
pnpm --dir dashboard test -- src/workspaces/knowledge/wiki-tab-relay.test.ts src/workspaces/knowledge/wiki-tab.test.ts src/workspaces/knowledge/knowledge.test.ts
pnpm --dir dashboard relay:check
pnpm --dir dashboard typecheck
```
Expected: pagination/filter/RBAC/Lint/error/SSE tests and Relay validation pass.

- [ ] **Step 5: Commit the second layer**

```bash
git add dashboard/src schema.graphql changelog.d docs/superpowers
 git commit -m "refactor(dashboard): Wiki 목록을 Relay fragment Connection으로 전환해요"
```
Add the layer with `gh stack add`, submit a draft PR and fill its changelog.

### Task 3: Detail, Search, Log and Batched Embed Reads

**Files:**
- Create: `dashboard/src/workspaces/knowledge/wiki-page-detail.ts`
- Create: `dashboard/src/workspaces/knowledge/wiki-search-results.ts`
- Create: `dashboard/src/workspaces/knowledge/wiki-log-panel.ts`
- Modify: `dashboard/src/workspaces/knowledge/wiki-tab.ts`, `wiki-embed-picker.ts`, `wiki-relay.ts`, `types.ts`
- Modify: `dashboard/src/components/common/markdown-embed-runtime.ts`
- Remove when unused: `dashboard/src/api/wiki.ts` DTO/read-cache exports
- Test: `wiki-tab.test.ts`, `wiki-tab-media.test.ts`, `wiki-embed-picker.test.ts`, `knowledge.test.ts`, `components/common/markdown-renderer.test.ts`; create focused `wiki-page-detail-relay.test.ts`
- Regenerate: `dashboard/src/__generated__/`
- Create: `changelog.d/<Task-3-PR-number>.md`

**Interfaces:**
- `WikiPageDetail_page`, `WikiSearchResult_hit`, `WikiLogPanel_log`, `WikiEmbedCard_page` fragments.
- `MarkdownEmbedRuntimeWikiPagesQuery($slugs: [String!]!)` returns input-ordered nullable canonical nodes.
- Embed hydration builds `ReadonlyMap<string, WikiEmbedCard_page$data>` once per response.

- [ ] **Step 1: Add failing detail/search/log/embed tests**

Assert selecting a slug preloads detail and disposes the previous reference, search runs only on submit, and Log loads only when selected. Error retry and epoch replacement must not write an older response into the current view.

For three Wiki cards plus one missing card, assert one `MarkdownEmbedRuntimeWikiPagesQuery` with deduplicated slugs, no `WikiTabIndexQuery`, input-order `null` handling and O(1) map lookup. Picker uses loaded Connection nodes and search hits rather than a second full index.

- [ ] **Step 2: Run focused tests to verify failure**

Run `pnpm --dir dashboard test -- src/workspaces/knowledge/wiki-page-detail-relay.test.ts src/components/common/markdown-renderer.test.ts`. Expected: FAIL on missing detail fragments and batch Wiki query.

- [ ] **Step 3: Implement remaining reads and batched hydration**

Colocate detail/search/log fragments and use preloaded query references with Suspense/ErrorBoundary. Preserve document tabs, selection, outgoing link navigation, Log/search selection and decode handling for future enum values.

Collect valid Wiki targets in `hydrateEmbedCards`, fetch them once with `fetchQuery` because this is non-React DOM work, unmask with `readInlineData`, and create a slug map. Keep artifact batching, epoch checks, IntersectionObserver media behavior and cleanup. Feed the picker canonical Connection/search fragments without a copied full-index DTO.

- [ ] **Step 4: Generate and verify Task 3**

Run:
```bash
pnpm --dir dashboard relay
pnpm --dir dashboard test -- src/workspaces/knowledge/wiki-page-detail-relay.test.ts src/workspaces/knowledge/wiki-tab.test.ts src/workspaces/knowledge/wiki-tab-media.test.ts src/workspaces/knowledge/wiki-embed-picker.test.ts src/workspaces/knowledge/knowledge.test.ts src/components/common/markdown-renderer.test.ts
pnpm --dir dashboard relay:check
pnpm --dir dashboard typecheck
pnpm --dir dashboard check:unreached
```
Expected: all focused tests pass and removed modules leave no unreachable imports.

- [ ] **Step 5: Commit the third layer**

```bash
git add dashboard/src changelog.d docs/superpowers
 git commit -m "refactor(dashboard): Wiki 상세와 임베드를 Relay Store로 통합해요"
```
Add/submit the third draft PR and fill its changelog.

### Task 4: Shared CAS Save Service and GraphQL Mutation

**Files:**
- Create: `lib/wiki_page_save.ml`, `lib/wiki_page_save.mli`
- Modify: `lib/server/server_dashboard_http_wiki.ml`
- Modify: `lib/graphql_api.ml`, `lib/graphql_api.mli`, `schema.graphql`
- Modify: `dashboard/src/workspaces/knowledge/wiki-tab.ts`, `wiki-page-detail.ts`, `wiki-relay.ts`, `types.ts`
- Test: `test/test_graphql_api.ml`, existing Wiki HTTP tests, `wiki-tab.test.ts`, `wiki-tab-media.test.ts`
- Regenerate: `dashboard/src/__generated__/`
- Create: `changelog.d/<Task-4-PR-number>.md`

**Interfaces:**
- `Wiki_page_save.save` accepts validated actor/body/note, optional replacement metadata and expected sha/revision; returns closed `Saved | Conflict_cas | Validation_failed | Unavailable` outcomes with saved revision/warnings.
- `Mutation.saveWikiPage(input: SaveWikiPageInput!): SaveWikiPageResult!` returns `SaveWikiPageSuccess | SaveWikiPageConflict | SaveWikiPageValidationFailure | SaveWikiPageUnavailable`.
- `WikiTabSaveMutation` selects `...WikiPageDetail_page` on both success and conflict pages.

- [ ] **Step 1: Add failing mutation and editor regression tests**

Server cases: create, update, create with unexpected CAS, update without CAS, stale CAS, source change, invalid input, unavailable storage, GET mutation refusal and non-admin denial. Assert REST keeps its existing status/body while GraphQL returns the typed union and canonical page.

Dashboard cases: create and update use one mutation; success updates detail/list/search without a second detail query; Connection/facet/Lint refetch once; stale tab retains original expected sha/revision; conflict contains the latest page and local diff; rebase retry uses the conflict revision; network/validation errors preserve the draft.

- [ ] **Step 2: Run Dashboard save tests to verify failure**

Run `pnpm --dir dashboard test -- src/workspaces/knowledge/wiki-tab.test.ts`. Expected: FAIL because no `WikiTabSaveMutation` exists and PUT is still called.

- [ ] **Step 3: Implement the shared save service and mutation**

Move the single lock, validation, CAS, atomic write, journal/index, audit, media checks and dataset announcement from the REST handler into `Wiki_page_save`. Keep JSON parsing and HTTP mapping in the server adapter. Execute both GraphQL save and post-save detail read through the same service result; return the current page in conflict without a client round trip.

- [ ] **Step 4: Convert the editor to `useMutation`**

Use `useMutation<WikiTabSaveMutation>` and generated input/union types. Spread the existing detail fragment on success and conflict pages, unmask in the event callback with `readInlineData`, and preserve the current draft state machine. Do not issue `loadPage` after success; refetch only Connection membership/facets/Lint. Do not create optimistic CAS revisions.

- [ ] **Step 5: Run the complete verification suite**

Run:
```bash
python3 scripts/gen_tui_graphql_query.py --check
pnpm --dir dashboard relay
pnpm --dir dashboard relay:check
pnpm --dir dashboard typecheck
pnpm --dir dashboard check:unreached
pnpm --dir dashboard test
pnpm --dir dashboard exec eslint src/workspaces/knowledge src/components/common/markdown-embed-runtime.ts src/components/common/markdown-renderer.test.ts src/api/wiki.ts
pnpm --dir dashboard build
git diff --check
```
Expected: all pass. Request exact-head targeted OCaml GraphQL, Wiki HTTP and TUI protocol tests. Exercise the actual Dashboard against a compatible backend: paginate, filter, read search/Log/Lint, hydrate embed cards, create, update and recover a CAS conflict. Save logs/screenshots only under `artifacts/`.

- [ ] **Step 6: Commit, review and submit the stack**

```bash
git add lib/wiki_page_save.ml lib/wiki_page_save.mli lib/server/server_dashboard_http_wiki.ml lib/graphql_api.ml lib/graphql_api.mli schema.graphql dashboard/src test changelog.d docs/superpowers
 git commit -m "feat(wiki): CAS 저장을 Relay mutation으로 통합해요"
```
Add/submit the top draft PR, fill all changelogs and PR evidence, then request independent current-head review for every layer. Resolve P0/P1/P2 findings, verify the complete stack metadata and checks, and integrate only through the top PR.
