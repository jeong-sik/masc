# Dashboard API Contract

> Parse external data once. Business logic receives domain values, not wire
> guesses.

## Contract

Every response consumed under `dashboard/src/api/` must pass through an
explicit schema in `dashboard/src/api/schemas/` before it reaches a component
or domain function.

- The schema owns both runtime decoding and the TypeScript output type:
  `Schema.Schema.Type<typeof ResponseSchema>`.
- API helpers return `Promise<Result<DomainValue, ApiError>>` using
  `dashboard/src/lib/result.ts` (or throw a feature-specific
  `SchemaDriftError` / `WireParseError` at boundary parsers); GraphQL reads use
  Relay (`useLiveQuery` / `useStoreRead`).
- Response interfaces, response casts, post-parse normalizers, permissive
  defaults, and generic `get<T>` at feature call sites are not allowed.
- Missing required fields, excess fields, invalid numbers, and unknown closed
  variants fail with a feature-specific schema-drift error.
- Request builders may keep dedicated input types. This contract governs
  external response data.

## Functional boundary

Strict wire-boundary decoding uses `Schema` (`WireSchema`, `WireParseError`)
from `dashboard/src/lib/wire-schema.ts` and `Result<A, E>` (`ok`, `err`) from
`dashboard/src/lib/result.ts`; do not introduce another Result or ad-hoc schema
representation.

```text
HTTP / SSE / Storage unknown
  -> WireSchema decode (`dashboard/src/lib/wire-schema.ts`)
  -> domain value or closed domain variant
  -> pure decision / projection
  -> ViewModel
  -> React
```

- Use `Schema.NullOr(inner)` when `null` is part of the wire contract, and
  `Schema.optional(inner)` or `Schema.optionalWith(inner, { exact?, default? })`
  when an object field may be omitted.
- Decode with `Schema.decodeUnknownResult` (returning `Result<A, WireParseError>`)
  or `Schema.decodeUnknownSync` at boundaries, resolving nullable/optional
  absence at the use-case boundary rather than re-normalizing across layers.
- Browser I/O belongs to runtime adapters. Pure business modules do not import
  browser globals.
- Transport, decode, and feature failures remain distinct typed errors until
  the outer view/logging boundary maps them to operator text.

## Decoder policy

Decode with all errors enabled and excess properties rejected. Endpoint
schemas describe the exact producer currently shipped by this repository.

- Do not accept legacy aliases or repair old payloads in the frontend.
- Do not collapse unknown enum values to a plausible default.
- An additive producer field is a contract change because excess properties
  are rejected. The producer, schema fixture, and consumer must land together;
  a server-only additive response change is not compatible with this client.
- If backend and dashboard must change together, update the producer fixture,
  schema, and consumer in the same PR.
- If an independently deployed producer is incompatible, fail visibly and
  track the producer correction as its own issue/PR.

## Async resource policy

Shared read controllers expose one 5-state `Observed<T>` signal from
`dashboard/src/core/resource-cache.ts`:

- `loading`
- `value { data, stale, updatedAt, refreshError? }`
- `absent { reason? }`
- `unreported { reason? }`
- `failed { error, retryable }`

GraphQL list and store reads use `useLiveQuery` (`src/core/relay-live-query.ts`)
and `useStoreRead` (`src/core/relay-store-read.ts`). Component-local reads and
mutations use `useLatestRead` and `useOneWrite` (`src/lib/use-request.ts`).

Reads use latest-wins `AbortController` and `sessionEpoch` cancellation. A
cancelled or stale-epoch request cannot update state. Unmount disposes
subscriptions, timers, and active abort controllers. Components must not
maintain parallel `data`, `loading`, `error`, or inflight Promise state for the
same resource.

## Incremental conversion

Each PR converts a complete endpoint or tightly related endpoint group:

1. Lock the producer shape with a positive fixture and drift cases.
2. Decode HTTP/SSE responses with `WireSchema` (`dashboard/src/lib/wire-schema.ts`)
   or feature-scoped `valibot` + `parseOrThrow` (`dashboard/src/api/schemas/drift-error.ts`),
   and GraphQL responses through Relay (`useLiveQuery` / `useStoreRead`).
3. Return `Promise<Result<DomainValue, ApiError>>` from API helpers.
4. Feed one `Observed<T>`, Relay hook, or `useLatestRead` / `useOneWrite` state
   from the view controller.
5. Remove duplicate ad-hoc decoders, permissive normalizers, and compatibility
   helpers in the same PR.

A single endpoint never mixes parallel schema decoders for the same wire shape.

## Verification

Every converted boundary includes:

- a complete current-wire success case;
- missing, excess, malformed, and unknown-variant failures;
- nullable (`Schema.NullOr`) and optional (`Schema.optional` / `Schema.optionalWith`) assertions where applicable;
- typed transport-error and schema-error propagation;
- cancellation and stale-completion coverage for its resource;
- a production bundle assertion proving Schema/runtime code does not enter the
  initial static closure unless the boot route requires it.

The PR description records focused tests, typecheck, lint, production build,
and bundle impact. Exact-head CI remains the merge authority.

## Endpoint note

`GET /api/v1/keepers/:name/chat/history` may include `delivery_key` only for
rows written through idempotent operation paths. Plain append rows omit it.
Consumers correlate accepted operations by exact `operation_id`; omission is
a real domain case, not a value to backfill.

Every history row — including autonomous-turn rows projected from typed turn
records rather than the chat store — must carry a non-blank `id`. The dashboard
does not read this route. It reads the page route below, whose rows come from
the chat store only; its decoder (`decodeHistoryRow` in
`dashboard/src/workspaces/keepers/chat-history-api.ts`) drops any row without a
non-blank `id` without an error surface.

The transcript tail and older direct conversation are separate reads.
`GET /api/v1/keepers/:name/chat/history/page` returns the
`masc.keeper_chat_history.page.v2` envelope with `messages`, `has_more` and
`next_cursor`. Both clients send the server's opaque string unchanged as
`cursor` on the next user request. Cursors bind the Keeper, physical file,
byte offset and anchor row; timestamps are display observations. Replacement
or a changed anchor refuses the old cursor. Pages are consecutive append rows,
so equal clocks, regressing clocks and tool-heavy turns do not create gaps.
Each raw file slice retains the existing 4 MiB resource window; a row larger than that window
is an explicit error and is never silently skipped. A malformed row rejects its
whole page. The dashboard retains loaded pages through tail refresh and live
appends. When a tail refresh has no row that is on screen, it reads the pages
before the tail, at most three of 400 rows, until one has, and shows the rows
between. If the gap still extends beyond those pages or an intermediate read
returns HTTP 500, the dashboard starts again at the tail. An invalid row, an
oversized row and a file read error all return 500. Once the file is readable,
the operator can load earlier rows from the new tail. An intermediate 503
keeps the current view for retry. A failed explicit request for earlier rows
preserves its last successful cursor for retry. A stale cursor retires the
retained pages and reloads the current tail. The next explicit request starts
from the newest file prefix.

## Non-goals

- OCaml-to-TypeScript schema code generation.
- Duplicating backend request validation in the dashboard.
- Changing backend wire contracts as part of a frontend-only conversion.
