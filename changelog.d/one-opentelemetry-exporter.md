### Fixed

- The spans of agent turns, model calls and tools now follow the `[otel]`
  settings and belong to the Keeper turn they ran in. Before, a second exporter
  read only `OTEL_EXPORTER_OTLP_ENDPOINT`: it kept sending with
  `[otel] enabled = false`, and sent nothing when the address came from
  `runtime.toml`.
- The `traceparent` MASC sends says that the span is recorded. Before, it said
  the opposite, and a receiver that follows it dropped its part of the trace.
