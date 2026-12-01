# Benchmark Runbook

Use the benchmark whose evidence matches the question being asked.

## Tool-Calling Quality

Aggregate the checked-in evidence fixture:

```bash
./scripts/harness_tool_call_quality.sh
```

The case catalog is `benchmarks/data/tool_call_quality_cases.json`. The script
passes the catalog and the evidence file through the benchmark CLI.

## Keeper Continuity Observation

For a real Keeper's sequence of constraints, corrections, topic changes and
stop/resume, use the [temporal observation harness](guides/KEEPER-TEMPORAL-CONTINUITY.md).
It captures exact operation/turn identities, canonical prepared input, replies
and recorded tool calls. Its semantic assessment does not create a pass
threshold.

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
