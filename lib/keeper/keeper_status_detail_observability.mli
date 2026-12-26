(** Model observability helpers for keeper status detail.

    Private helper for {!Keeper_status_detail}. *)

type runtime_sample =
  { runtime_id : string option
  ; turn_id : int option
  ; observed_at : string option
  ; attempts_observed : int option
  }

val latest_runtime_sample :
  metrics_store:Dated_jsonl.t ->
  (runtime_sample option, Dated_jsonl.read_error) result
(** The newest recorded turn with runtime metrics, independent of later
    heartbeats. The store keeps only the fields used in the status response. *)

val model_observability_json :
  current_runtime_id:string option ->
  runtime_blocker_class:Keeper_status_bridge.runtime_blocker_class option ->
  runtime_trust:Yojson.Safe.t ->
  (runtime_sample option, Dated_jsonl.read_error) result ->
  Yojson.Safe.t
