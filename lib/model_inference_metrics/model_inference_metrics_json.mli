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
    cost is null for no samples or any lane with incomplete cost evidence. *)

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

(** The typed history behind {!runtime_metrics_json}. A failed decision-log
    read is [Runtime_history_unavailable], never empty or partial totals
    labelled as ready. *)
type runtime_history =
  | Runtime_history_unavailable of decision_read_error
  | Runtime_history_ready of runtime_history_ready

val runtime_history :
  bucket_minutes:int -> Model_inference_metrics_kept.reading -> runtime_history

(** Operator-only runtime history of a reading; see
    {!Model_inference_metrics.runtime_metrics_json}. *)
val runtime_metrics_json :
  observed_at:float
  -> window_minutes:int
  -> bucket_minutes:int
  -> Model_inference_metrics_kept.reading
  -> Yojson.Safe.t

(** {!runtime_metrics_json} of a reading from nothing kept. *)
val compute_runtime_metrics_json :
  base_path:string -> window_minutes:int -> bucket_minutes:int -> Yojson.Safe.t
