(** Reads the frame that ends a turn: its answer, usage, failure, and the quota that stopped it. *)

val result_turn_id :
  expected_session_id:string -> (string * Yojson.Safe.t) list ->
  (string, Runtime_claude_error.error) result

type result_header =
  { subtype : string
  ; is_error : bool
  ; startup_failure_reason : Runtime_claude_error.startup_failure_reason option
  }

val parse_result_header :
  (string * Yojson.Safe.t) list -> (result_header, Runtime_claude_error.error) result

val startup_result_identity :
  session_mode:Runtime_claude_turn.session_mode -> expected_session_id:string ->
  (string * Yojson.Safe.t) list -> (string * result_header, Runtime_claude_error.error) result

type result_phase =
  | Pre_initialize
  | Post_initialize

(** The rate-limit events of one turn, newest first, one for each window. *)
module Turn_rate_limits : sig
  type t

  val empty : t
  val note_rate_limit : Runtime_claude_turn.rate_limit -> t -> t
  val latest : t -> Runtime_claude_turn.rate_limit option
  val newest_first : t -> Runtime_claude_turn.rate_limit list
end

val parse_result_body :
  phase:result_phase -> header:result_header -> rate_limits:Turn_rate_limits.t ->
  api_error_cause:Runtime_claude_turn.api_error_cause option -> tool_effect_attempted:bool ->
  response_emitted:bool -> turn_id:'a -> usage:'b -> (string * Yojson.Safe.t) list ->
  ('a * string option * 'b, Runtime_claude_error.error) result
