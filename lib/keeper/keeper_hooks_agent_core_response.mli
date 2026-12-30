(** What one Agent Core response of a Keeper turn leaves behind: metrics, the
    turn's log line, its raw cost row, its reasoning in the trajectory, and the
    live event. An official client's own usage reports are written from here
    too, since both are raw rows of the same ledger. *)

type attempt_usage =
  | Agent_core_attempt
      (** Agent Core hands [AfterTurn] every provider response. *)
  | Client_stream_attempt of { reported : bool }
      (** An official client reports usage on its own stream. [reported] is
          whether a report of this attempt reached {!emit_client_usage_report}. *)
(** How the dispatched attempt's usage becomes visible. {!record} decides from
    it whether the response still needs a raw row. *)

val task_for_usage : meta:Keeper_meta_contract.keeper_meta -> string option
(** The turn's current Task, for the reading in memory and its durable row.
    [None] means the turn has none. *)

val emit_client_usage_report :
  ?operation_id:Keeper_operation_id.t ->
  masc_root:string ->
  task_id:string option ->
  agent_name:string ->
  trace_id:string ->
  keeper_turn_id:int ->
  ?runtime_attempt:(string * string * int) ->
  Keeper_client_usage_report.t ->
  unit
(** Append one raw cost-ledger row for a usage report an official client sent
    on its own stream, under the scope the client reports in, keyed by the
    client turn and conversation it names. *)

val visible_text : Llm_provider.Types.content_block list -> string
(** The text a person reads, without reasoning, tool calls and media. *)

type t =
  { meta_ref : Keeper_meta_contract.keeper_meta ref
  ; operation_id : Keeper_operation_id.t option
  ; trace_id : string
  ; keeper_turn_id : int
  ; trajectory : Trajectory.accumulator option
  ; current_runtime_attempt : unit -> (string * string * int) option
  ; current_attempt_usage : unit -> attempt_usage option
  ; reserve_response_capture :
      runtime_attempt:(string * string * int) option -> turn:int -> Keeper_request_prefix.t Lazy.t option
  ; on_usage :
      task_id:string option ->
      response_id:string ->
      ordinal:int ->
      model:string ->
      Keeper_usage_resolution.sample option ->
      unit
      (** Told the reading of every response that is one provider request. *)
  }
(** What the responses of one Keeper turn have in common. *)

val record : t -> turn:int -> tool_calls_made:int -> Agent_core.Types.api_response -> unit
(** [turn] is Agent Core's ordinal of the response, and [tool_calls_made] the
    number of calls that ended since the response before it. *)
