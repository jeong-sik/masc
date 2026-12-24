(** JSON and prompt serializers for model inference metrics. *)

open Model_inference_metrics_entry

val public_runtime_lane_label : string -> string
val to_json : aggregate -> Yojson.Safe.t
val render_keeper_prompt_feedback : aggregate -> string
(** Redacted planning feedback. Pricing and billing fields are excluded. *)
val compute_cost_latency_json :
  base_path:string -> window_minutes:int -> (Yojson.Safe.t, read_error) result
(** Decision read failures propagate to the cache. Token and cost totals are
    nullable: a field is a complete total only when every successful sample in
    its lane reports that field. Explicit reported zero remains zero. Global
    cost is {!Model_inference_metrics_aggregate.fleet_cost_usd} of the lanes. *)

(** One runtime of the history: its totals and buckets, and the number of
    readings (requests no decision describes) that counted for it. *)
type runtime_history_row =
  { rh_stats : model_stats
  ; rh_reading_count : int
  }

type runtime_history_ready =
  { rh_attributed_entries : int  (** Turns that counted for a runtime. *)
  ; rh_attributed_readings : int  (** Readings that counted for a runtime. *)
  ; rh_unattributed_entries : int
        (** Entries no runtime could be named for. *)
  ; rh_cost_read : cost_read_result
  ; rh_runtimes : runtime_history_row list
  }

(** What [Query.runtimeMetrics] answers from. A failed decision-log
    read is [Runtime_history_unavailable], never empty or partial totals
    labelled as ready. *)
type runtime_history =
  | Runtime_history_unavailable of decision_read_error
  | Runtime_history_ready of runtime_history_ready

val runtime_history :
  bucket_minutes:int -> Model_inference_metrics_kept.reading -> runtime_history
