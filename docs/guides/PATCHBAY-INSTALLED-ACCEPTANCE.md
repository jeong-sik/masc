# A12 installed Patchbay acceptance

The existing **Manual probe artifacts** workflow (`linux-x64-probe.yml`) accepts
`target=linux-x64` (or `macos-arm64`) and `capture_patchbay_http=true`. Dispatch it
on the exact branch/commit being evaluated; this runtime target uses the workflow
ref, not `candidate_sha`. This option adds no scheduled or pull-request workflow.

The workflow builds the production server and Dashboard from that ref and runs
`scripts/patchbay-installed-acceptance.py`. It creates two independent private
HOME/XDG directories, installation prefixes and workspaces. Each installation
uses `install_server_and_dashboard`, the normal local install transaction; the
browser reads the bundle beside the installed `masc`, without a dev server.
The driver verifies the native build commit, clean embedded source identity,
Dashboard build identity and committed harness bytes before the journey.

Each run logs in as that fresh workspace's local operator through the normal HTTP
route. Playwright selects IT Studio from the shipped presets, previews eight
cables, applies/saves the disabled patch, reads the real GraphQL projection,
reloads and reopens it, and compares all eight source/target pairs with the
server template. Independent GraphQL readbacks use native Chromium `fetch` from
the authenticated same-origin page. Playwright APIRequestContext does not share
Chromium's handling of Secure session cookies on HTTP IP loopback; the refusal
phase therefore also navigates to the actual Dashboard before its fresh query. After a clean server shutdown, the driver writes a version-2
engine-state probe and four retired source-family patches, then starts the same
installation again. GraphQL must report the v2 hard cut and individually reject
Schedule, Connector, Candle and Artifacts, while retaining the valid saved patch.
The original v2 file bytes must remain unchanged after shutdown.

`a12-installed-<target>-<commit>-attempt-<n>` contains only `evidence/`:

- `acceptance.json`: source commit, binary digest, Dashboard identity, harness
  digests, two isolated locations, exit codes and an aggregate `passed` result.
- `run-1/` and `run-2/`: browser results, GraphQL save/reopen and refusal readbacks,
  preview and reopened screenshots.

The sibling `private/` tree holds disposable auth files and raw process logs and
is **not uploaded**. Playwright errors can include request/response cookies and
CSRF headers: its stdout/stderr and original diagnostics stay in `private/`.
Public failures contain fixed stage/check/kind values and allowlisted HTTP
status, JSON-decode/error counts, fixture-presence booleans and cable counts,
never exception messages or response headers. No host provider credentials or connector configuration are
inherited. The existing Item HTTP fixture supplies an inert loopback provider;
Keepers are absent, autonomous/reactive work is disabled, and browser requests
outside the owned loopback origin are blocked. The readiness deadline bounds a
failed CI startup; it is not a product retry policy. Every child starts in a probe-owned process group. SIGTERM/SIGINT unwind cleanup;
Node receives the signal so Playwright can close its own Chromium process group.
Every started server is reaped, and a forced shutdown fails acceptance. The final
`acceptance.json` document is also printed as one JSON line on stdout with
`kind="a12-installed-acceptance"`, including partial results on cancellation.

The original local prototype was `artifacts/a12-combined/{run-http.py,browser.mjs}`
from [the A12 installed proof](https://github.com/jeong-sik/masc/pull/58340#issuecomment-7611158481).
This tracked entrypoint replaces its machine-specific paths and manual refusal
checks. A source review of this driver is not an execution result: acceptance
requires both runs' actual successful artifacts at the final integrated commit.
