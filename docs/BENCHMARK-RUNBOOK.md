# Benchmark Runbook

The coding outcome evaluation runs a live Keeper on self-contained tasks. Its
corpus, runner and report are described in
[benchmarks/coding](../benchmarks/coding/README.md).

## Isolated Server Ports

An isolated benchmark or campaign server must not bind the production ports
8935 (HTTP) or 8938 (HTTPS). Pick a port at 9400 or above,
the way the harness smoke runners already do. A server that already holds
either port keeps the production server from binding it.

## Evidence Boundary

- Wrapper success proves only the named benchmark phase and emitted evidence.
- Local benchmark output is not exact-head CI proof.
- Deployment proof requires a separately identified running binary and commit.

## Release Evidence

Use the [release evidence procedure](RELEASE-EVIDENCE.md) for installation,
startup, MCP and Dashboard smoke captures, and the Keeper lifecycle
conformance receipt. The Keeper continuity harness above observes operation
and turn continuity on a running server.
