(** What [Query.toolQuality] answers from: the Keeper tool-call log as rates
    per tool, Keeper, runtime, thinking mode and hour, with failure outputs
    classified into canonical reason codes. *)

val classify_failure_output : string -> string
(** Map a raw tool-call failure output (which may carry an
    [error: ] / [tool_error: ] prefix and a JSON envelope) to a
    canonical reason code. Falls back to a normalised free-text
    classification or to ["parse_error"] /
    ["unknown_error"] / ["empty_output"] when nothing matches. *)

val unknown_runtime_profile_bucket : string
(** Bucket emitted by {!aggregate_summary} when a tool-call record carries no
    [runtime_profile] evidence at either the top level or in
    [runtime_contract]. *)

type sampling = private
  | Window_hours of float
  | Recent_n of int
(** Effective data selection. A positive window reads every retained call in
    that period; a recent count reads only the most recent calls. Constructors
    are private so cache identity and aggregation share the selected mode. *)

val select_sampling : ?n:int -> ?window_hours:float -> unit -> sampling
(** Preserve the aggregation boundary's selection: positive [window_hours]
    takes priority over [n]; absent/nonpositive/NaN windows select recent [n],
    whose default is [5000]. No route-specific clamping occurs here. *)

val bounded_sampling : ?n:int -> ?window_hours:float -> unit -> sampling
(** {!select_sampling} after the bounds a request is held to: a count is kept
    in [1, 50000], and a positive finite window in [0.1, 168] hours. Anything
    else as a window selects the recent count. *)

module Summary : sig
  type rate_row =
    { name : string
    ; calls : int
    ; success_pct : float
    }

  type tool_row =
    { rate : rate_row
    ; avg_ms : float
    ; output_truncated_count : int
    ; avg_output_chars : float
    }

  type failure_row =
    { category : string
    ; count : int
    }

  type hour_row =
    { hour : string
    ; hour_calls : int
    ; hour_success : int
    ; hour_success_rate : float
    ; hour_result_bytes : int
    }

  type t =
    { sampling : sampling
    ; generated_at : string
    ; total : int
    ; success : int
    ; failure : int
    ; deferred : int
    ; unsettled : int
    ; malformed : int
    ; success_rate : float
    ; by_tool : tool_row list
    ; by_keeper : rate_row list
    ; by_runtime : rate_row list
    ; by_model : rate_row list
    ; by_lane : rate_row list
    ; by_thinking_mode : rate_row list
    ; by_tool_choice : rate_row list
    ; failure_categories : failure_row list
    ; hourly_trend : hour_row list
    }
end

val aggregate_summary :
  sampling -> (Summary.t, Keeper_tool_call_log.index_error) result
(** [Error] when the tool-call index cannot be read, never an empty
    aggregate. *)
