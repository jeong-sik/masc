
(** Dashboard_tool_source_freshness — source-freshness metadata
    helpers for the dashboard tool-quality panel.

    Each "source" is a JSONL store under
    [<workspace>/.masc/<store-name>/]. The dashboard's
    tool-quality panel renders a freshness card per source with:
    fresh-rate ([latest_age_s] vs [freshness_slo_s]),
    entry count, last-seen timestamp, and any active coverage
    gaps surfaced through {!Telemetry_coverage_gap}. *)

val tool_call_freshness_slo_s : float
(** Five minutes. A tool-call source whose newest row is older than this is
    reported as stale, in the tool-quality panel and in the per-Keeper tool
    statistics and tool calls. *)

val keeper_tool_call_io_fields :
  dashboard_surface:string ->
  unit ->
  (string * Yojson.Safe.t) list
(** Convenience wrapper around [metadata_fields] for the keeper
    tool-call I/O source:
    - [source_name = "tool_call_io"]
    - [source_producer = "keeper_hooks_agent_core|mcp_server_eio_call_tool"]
    - [freshness_slo_s = 300.0] (5 minutes)
    - [durable_store] resolved via
      [Keeper_tool_call_log.store_dir] (defaulting to ["" ] when
      the store is unavailable)
    - [latest_record] from [Keeper_tool_call_log.read_latest].

    The producer string uses ["|"] as an OR-separator because
    two different code paths persist into the same store; the
    UI displays it verbatim so the operator can grep either
    side. *)
