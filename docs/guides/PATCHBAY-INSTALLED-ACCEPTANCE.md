# A12 installed Patchbay acceptance

The existing **Manual probe artifacts** workflow (`linux-x64-probe.yml`) accepts
`target=linux-x64` (or `macos-arm64`) and `capture_patchbay_http=true`. Dispatch it
on the branch containing the commit under evaluation. The runtime target builds
the workflow ref and ignores `candidate_sha`. This option adds no scheduled or
pull-request workflow.

## Open the result

Download `a12-installed-<target>-<commit>-attempt-<n>` from the run, unzip it,
and open **`index.html`** in a browser. The file embeds its screenshots. It
works on its own without a server, login or network connection.

1. Check the source commit and the overall result. Select **설치 1** or
   **설치 2** to inspect that installation.
2. Compare the preview with the saved patch. **원본 크기로 보기** shows the
   desktop captures at their original size. Scroll inside either image to
   inspect individual jacks.
3. Expand the **320px** section to see each menu while its keyboard target
   has focus. The screenshots show the isolated test workspace. They cannot
   send a webhook, trigger a schedule or modify a patch.

**미확인** means the probe lacks the evidence for that check. For example, if
a menu capture stops before Escape, focus return remains unverified and that
image is marked **캡처 미확인**. **실패** marks a recorded failure of the
check itself. For **확인 미완료**, keep the archive and inspect
`acceptance.json` and the corresponding run's browser receipts. A missing or
damaged receipt or screenshot cannot produce a passing report. A run stopped
before the report writer is verified may have no HTML.

## What the probe exercises

The workflow builds the production server and Dashboard from that ref and runs
`scripts/patchbay-installed-acceptance.py`. It creates two independent private
HOME/XDG directories, installation prefixes and workspaces. Each installation
uses `install_server_and_dashboard`, the normal local install transaction.
The browser reads the bundle beside the installed `masc`.
The driver verifies the native build commit, clean embedded source identity,
Dashboard build identity and committed harness bytes before the journey.

Each run logs in as that fresh workspace's local operator through the normal HTTP
route. Playwright selects IT Studio from the shipped presets, previews eight
cables, applies/saves the disabled patch, reads the real GraphQL projection,
reloads and reopens it, and compares all eight source/target pairs with the
server template. After it records the reopened patch, Playwright switches to a
320×784 viewport. It opens Presets, Walkthrough, Filter, Modules and Add. Each
panel must fit inside the viewport without horizontal scrolling. End must reach
the last enabled menu action. Filter is a dialog, so Tab must reach its first
button. The focused button must be visible at its centre, and Escape must
return focus to the trigger.

Readbacks use Chromium `fetch` from the authenticated Dashboard page in both
phases. This keeps Secure session cookie handling consistent on HTTP loopback.
After a clean shutdown, the driver writes a version-2 engine state and five
disabled patch files, then restarts that installation.

- The saved IT Studio patch must still be disabled. The eight cable IDs and
  both endpoints must match the first saved readback, including after restart.
- The `schedule:probe.out.tick` cable must load with its direct Keeper inbox
  destination. The patch stays disabled. This checks the stored address only.
  It does not exercise a running schedule.
- `schedule:probe.out.failed`, Connector, Candle and Artifacts must each produce
  an `invalid_schema` refusal at the source jack. Schedule has a tick producer
  and no failed output.
- GraphQL must report the version-2 state as malformed, and the file must
  remain byte-for-byte unchanged after shutdown.

The workflow uploads only the contents of `evidence/`.

- `index.html` is the standalone view. Its images are limited to the named
  captures whose bytes match the Playwright receipt for that installation.
- `acceptance.json`: source commit, binary digest, Dashboard identity, harness
  digests, two isolated locations, exit codes and an aggregate `passed` result.
- `run-1/` and `run-2/`: browser results, GraphQL save/reopen and refusal readbacks,
  preview and reopened screenshots, and five `menu-*.png` captures per installation.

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
