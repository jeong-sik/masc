### Upgrade notes

- A server that sent agent_core spans with `OTEL_EXPORTER_OTLP_ENDPOINT` alone
  now needs `[otel] enabled = true` in `runtime.toml`, or
  `MASC_OTEL_ENABLED=true`. Without it nothing is sent, and the server log says
  so at startup.
- Saved searches over agent_core spans need new names: `gen_ai.turn` (text) is
  `agent_core.turn` (a number), `service.name` is `masc` or `OTEL_SERVICE_NAME`
  instead of `agent-sdk`, and these spans no longer carry
  `gen_ai.operation.name`.
- The `masc.keeper.turn.usage` event is on the `hook_invoke/after_turn` span
  inside the Keeper turn, no longer on the Keeper turn span itself.

### Fixed

- The spans of agent turns, model calls and tools now follow the `[otel]`
  settings and belong to the Keeper turn they ran in. Before, a second exporter
  read only `OTEL_EXPORTER_OTLP_ENDPOINT`: it kept sending with
  `[otel] enabled = false`, and sent nothing when the address came from
  `runtime.toml`.
- The `traceparent` MASC sends says that the span is recorded. Before, it said
  the opposite, and a receiver that follows it dropped its part of the trace.
