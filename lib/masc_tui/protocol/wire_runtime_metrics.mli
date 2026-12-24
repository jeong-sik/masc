(** Runtime metrics wire codecs: calls, tokens, cost and latency of each runtime over time. *)

open Masc_tui_core

val runtime_metrics_path : string

(** Why the history cannot be answered: the decision log did not read. *)
type runtime_metrics_unavailable_cause =
  | Runtime_metrics_directory_unavailable
  | Runtime_metrics_files_unreadable of int
  | Runtime_metrics_rows_invalid of {
      malformed_rows : int;
      schema_violation_rows : int;
    }

type runtime_metrics_state =
  | Runtime_metrics_ready
  | Runtime_metrics_unavailable of runtime_metrics_unavailable_cause

type runtime_metrics_snapshot = {
  state : runtime_metrics_state;
  observed_at_unix : float option;
  window_minutes : int;
  attributed_entries : int;
  unattributed_entries : int;
  runtimes : Wire_model_metrics.model_metrics_row list;
  hourly_buckets : Wire_model_metrics.aggregated_metrics_bucket list;
  fleet_cache_hit_pct : float Observed.t;
  fleet_cost_usd : float Observed.t;
  fleet_input_tokens : int;
  fleet_output_tokens : int;
  fleet_cache_read_tokens : int;
  fleet_cache_creation_tokens : int;
  fleet_tool_calls : int;
}

val decode_runtime_metrics :
  observed_at:Clock.Mono.t ->
  Yojson.Safe.t ->
  (runtime_metrics_snapshot, string) result
