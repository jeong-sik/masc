# Focused manual checks

Run these existing checks when changing their production boundary. They are
explicit manual checks, not an additional PR or release gate. Run commands
from the repository root and record the exact head, command, exit status and
observed scope. The constitution governs build and CI requests.

## Shell boundaries

```bash
bash test/test_monitor_system_health_paths.sh
bash test/test_deploy_preflight.sh
```

The monitor check calls the real `scripts/monitor-system-health.sh` path
resolver with an isolated base directory. It checks the default and overridden
pressure-file paths and rejects missing or relative base paths. It does not
measure host pressure, sample a running server or test pressure delivery.

The deployment check copies the actual install and preflight scripts into a
temporary repository and runs them with a controlled helper. A rejected runtime
configuration must leave the install prefix absent. Separate helper outcomes
cover missing, accepted, caller-owned and unsupported browser Add-on
declarations. This checks the shell consumer of the helper result; it does not
validate a real runtime TOML, install a built binary or start a server.

## Dashboard fixture rendering

### Browser Add-ons and schedules

With dashboard dependencies installed, create a standalone HTML file from
the dashboard's Add-ons and schedule components.

```bash
pnpm --dir dashboard preview:lanes
```

Open `artifacts/dashboard/browser-schedules/index.html` in a browser. Pick a
space, read its tabs and refresh the workers. In **Work → 예약**, edit an
example, create another and cancel it. The preview uses in-memory responses.
Reloading resets the examples. It never runs jobs or computes the next
occurrence of a recurring job.

The same file also works in the dashboard artifact viewer, where scripts
are disabled. Expand a space or a schedule to inspect its example data.
The read-only view uses the same examples as the interactive screen.
Expand a cancelled schedule to confirm that it has no upcoming run.
The preview bundles a sample worker and a simulated session from the
dashboard test fixtures. It uses no account or worker from the live workspace.

To exercise these interactions in Chromium, run
`pnpm --dir dashboard preview:lanes --check`. This needs Playwright Chromium
(`pnpm --dir dashboard exec playwright install chromium` on first use).
The check opens the generated file and blocks HTTP requests. It exercises
the rack refresh, schedule editing and the script-disabled iframe without
connecting to a MASC server.

To include a link to a real dashboard, pass its public base URL when
generating the file, for example
`pnpm --dir dashboard preview:lanes --dashboard https://example.org/dashboard/`.
The address becomes part of the file. Opening the link opens the dashboard
in a separate tab and does not transfer the examples.

### Chat component cases

With the dashboard dependencies installed, run the existing component cases:

```bash
pnpm --dir dashboard test src/demo/keeper-chat-interleave-contract-fixture.test.ts src/demo/keeper-chat-tool-output-failure-contract-fixture.test.ts
```

These fixtures render production `ChatTranscript` components in happy-dom.
The interleave case supplies controlled exact tool-call lookup responses; the
failure case supplies failed hydration and missing-coverage observations.
Their assertions check component rendering and interaction against fixture
state. They do not exercise a server producer, a live Keeper conversation,
SSE delivery or actual browser visibility.

Dashboard harness scripts start and stop Vite through
`scripts/harness/lib/dashboard_dev_server.sh`. When changing that file,
run:

```bash
bash scripts/test-harness-dashboard-dev-server.sh
```

It puts a fake `node_modules/.bin/vite` behind the helper and checks that a
stop leaves no process, that a script ended by SIGINT, SIGHUP, SIGTERM or a
SIGKILL of its process group leaves no server, and that a start fails when the
server never answers or is not the only listener on the port. It needs
`python3`, `curl` and `lsof`. It does not start Vite or a browser.

A fixture DOM check does not prove the backend producer, live delivery,
deployment or a current fleet.
A production-path regression claim needs the actual producer/consumer evidence
and an appropriate failing control for that path.
