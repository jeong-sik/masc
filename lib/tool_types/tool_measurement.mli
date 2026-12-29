(** The common vocabulary and ranks of live and retained tool calls. *)

type disposition = Completed | Deferred | Failed
type percentile = Tool_rank_laws.percentile = P50 | P90 | P95 | P99

val disposition : ('ok, 'later, 'error) Tool_result.disposition -> disposition
val disposition_of_string : string -> (disposition, string) result

val disposition_to_string : disposition -> string
val disposition_to_yojson : disposition -> Yojson.Safe.t
val disposition_of_yojson : Yojson.Safe.t -> (disposition, string) result
val pp_disposition : Format.formatter -> disposition -> unit

val terminal_success : disposition -> bool option
(** A deferred call has neither succeeded nor failed. *)

val terminal_outcome : disposition -> Tool_result.tool_call_outcome
(** For consumers that know only terminal outcomes, [Deferred] is [Unknown]. *)

val valid_duration : float -> bool
(** A measured duration can be zero. Negative or non-finite values do not
    describe a latency sample. *)

val rank : percentile -> count:int -> int option
(** Zero-based rank in ascending order. Round the requested fraction of
    [count - 1] to the nearest integer, taking the higher rank on a tie.
    [None] means the population has no samples. *)
