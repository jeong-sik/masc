(** Cache evidence for the attempt that produced the answer. This is a
    projection of the turn's existing resolutions. It neither resolves usage
    again nor advances a cursor. No prompts or conversation IDs are stored. *)
type counts = Prompt_cache_counts.t

val of_sample : Keeper_usage_resolution.sample -> counts option
(** [None] if reads are unknown or the reported components do not fit. *)

type counter_boundary =
  | Aligned of counts
      (** Removing this response's first request from its simultaneous
          counter lands on the cursor for the same conversation. A
          resume also requires a matching previous settlement. *)
  | Discontinuous
      (** The candidate and the cursor disagree. This does not identify
          the owner of the difference. *)
  | Unverified
      (** Missing evidence, or an echo with no subsequent measurement. *)

val boundary_to_string : counter_boundary -> string

val check_counter_writes :
  observation:Keeper_usage_resolution.sample option ->
  total:counts -> counter_boundary -> counter_boundary
(** The cumulative reading, its delta and the attributed first request
    must agree on whether the client reports writes. Applied both at
    capture and when reading a saved counter. *)

type source =
  | Counter of counter_boundary
  | Client of counts option
      (** First measured root request, or an older receipt with no explicit
          counter boundary. The client's total
          is already in the metrics row's usage resolution. *)
  | Requests of { first : counts; total : counts; count : int }
      (** Every response on the final lane attempt, in order, counted once. *)
  | Incomplete
      (** Some response of that attempt had no usable measurement. *)

type t = private
  { source : source
  ; excluded_attempts : int
  ; excluded_readings : int
  }

val capture :
  starting_cursor:Keeper_usage_resolution.cursors ->
  attempt_count:int ->
  resolved:Keeper_turn_spend.turn_resolution ->
  runtime:Runtime_observation.runtime_observation option ->
  t option
(** [None] if the final attempt did not report, or its identity is missing
    or disagrees with the result. Only the last client reading is shown
    after a conversation switch or counter reset. *)

val to_json : t -> Yojson.Safe.t
val of_json : Yojson.Safe.t -> (t, string) result
val counts_to_json : counts -> Yojson.Safe.t
val contains : counts -> counts -> bool
(** [contains total part] checks the partition of both reads and other input. *)

val valid_series : count:int -> first:counts -> last:counts -> total:counts -> bool
(** The end points must fit together in the sum. If there are no intermediate
    responses, the end points alone must explain the entire measurement. *)
