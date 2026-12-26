(** One official-client candidate attempt as the lane walk receives it.

    The official-client adapters (Antigravity, Claude Code, Codex, ACP)
    return this one outcome and record into this one effect cell. What makes a
    client's reading an effect stays in its adapter; [Runtime_walk_laws]
    decides how readings combine. *)

type invocation
(** Whether the official client's run callback was entered, and whether it
    reported that the turn input never left this process. *)

type outcome = private
  { invocation : invocation
  ; provider_returned_at : float option
      (** Wall time of the selected response in the last capacity
          attempt, before client cleanup. If the ACP host stops the turn,
          this is when the watcher saw the stop, before cancellation.
          A local refusal or an exception can lack an observation. *)
  ; quota_reset_at : float option
      (** A typed absolute reset, in the same clock as [provider_returned_at].
          Relative HTTP retry hints are handled separately. *)
  ; result : (Runtime_agent.run_result, Agent_core.Error.t) result
  ; failed_execution : Runtime_observation.runtime_observation option
      (** Execution the client measured before returning its failure. *)
  ; settled_session : Keeper_official_client_session_store.t option
  ; pending_result_receipts : Keeper_client_tool_outbox.consumption option
      (** [Some] names exact receipt snapshots of a durably settled candidate,
          not acceptance. [None] carries no authority on failed/prevalidation
          results. The caller accepts first, then settles with its final stop reason. *)
  ; effect_disposition : Keeper_provider_attempt_effect.t
  }

val result_time : now:(unit -> float) -> outcome -> float
(** Prefer a protocol return. Sample the local boundary only for paths
    where the client did not report one. *)

val refused_before_dispatch : Agent_core.Error.t -> outcome
(** An attempt that ended before the client was reached: no settled session,
    no receipts, and [No_effect_observed]. *)

val before_input
  :  input_started:bool
  -> on_input_never_sent:(unit -> unit)
  -> ('a, 'error) result
  -> ('a, 'error) result
(** Report a local admission failure before writing the input. A prior
    write on this attempt, including on a capacity retry, takes precedence.
    This judgment depends on the adapter's evidence, never the error text. *)

val dispatch_of_client_result :
  ('a, Agent_core.Error.t) result -> Keeper_attempt_dispatch.t
(** Classify a client result using its explicit local preparation markers. *)

val dispatch_evidence :
  outcome -> finalized:('a, Agent_core.Error.t) result -> Keeper_attempt_dispatch.t
(** An attempt refused by local admission never reached the client, and a
    failed attempt that reported {!recorder.on_input_never_sent} never sent it
    the turn. Both are [Rejected_before_dispatch]. Otherwise use the finalized
    result, including guidance preparation. *)

module Effect_cell : sig
  type t
  (** The effect reading of one attempt. It starts at [No_effect_observed].
      [Runtime_walk_laws.note] and [effect_of] fold the reports below, in the
      order they come, into the reading. *)

  val create : unit -> t

  val attempted : t -> unit
  (** An effect-capable handler was entered. The reading is
      [Effect_attempted] from then on. *)

  val own_call : t -> call_id:string -> unit
  (** The client reports a call it ran itself, under its own id, and the call
      may have reached outside its session. The reading is
      [Effect_attempted] until the client calls it {!session_work}. A call
      without an id can never be told apart again, so it is {!attempted}. *)

  val session_work : t -> call_id:string -> unit
  (** The client says that this call of its own was work on its own session.
      Only what {!own_call} said of the same id is taken back. *)

  val unobserved : t -> unit
  (** Effects may have run out of MASC's sight. A reading of
      [No_effect_observed] becomes [Observation_unavailable];
      [Effect_attempted] stays. *)

  val quiet : t -> unit
  (** The client's own durable record shows it did nothing outside its
      session. This takes back {!unobserved} and nothing else. *)

  val text_shown : t -> unit
  (** Somebody was shown text of this attempt. No later report takes that
      back: an answer that starts over would be a second one. Without an
      effect the reading is [Observation_unavailable]. *)

  val read : t -> Keeper_provider_attempt_effect.t

  val watch_text :
    t -> (Agent_core.Types.sse_event -> unit) -> Agent_core.Types.sse_event -> unit
  (** Hands the event on, and reports {!text_shown} when it carries text. For a
      stream whose reader sees the text as it comes. *)
end

val may_start_smaller :
  input_source:Keeper_request_source.t ->
  official_client_continuation:'checkpoint option ->
  Effect_cell.t ->
  bool
(** Whether this turn may go to the same client once more, as a new start with
    less of the Keeper's history ([Runtime_walk_laws.may_resend]). It may not
    when something of the attempt could happen twice, when the caller made the
    input and nobody may cut it, or when the turn goes on in a session that the
    client keeps. *)

val fence_effect_capable_call :
  observe_effect_attempted:(unit -> unit) ->
  Keeper_official_client_host.dynamic_tool ->
  Keeper_official_client_host.dynamic_tool
(** The tool every official client calls MASC through. Entering it for an
    input its producer declares [Effect_possible] calls
    [observe_effect_attempted] before the handler runs: the handler may commit
    and then raise or be cancelled, so observing only its return would reopen
    a duplicate-effect window. An input declared [Read_only] cannot change the
    work and observes nothing (#53702). Neither does a call that its client
    withdrew before it started, because the host does not start it. *)

module Response_clock : sig
  type t
  val restart : t -> unit
  val record : ?quota_reset_at:float -> t -> float -> unit
  val read : t -> float option
end
(** The start-history retry loop shares the recorder across attempts.
    Restart this clock when that loop starts a fresh request. *)

type recorder =
  { on_session_settled : Keeper_official_client_session_store.t -> unit
  ; on_results_ready : Keeper_client_tool_outbox.consumption option -> unit
  ; on_failed_execution : Runtime_observation.runtime_observation -> unit
  ; response_clock : Response_clock.t
  ; on_input_never_sent : unit -> unit
      (** The attempt failed and no write of the turn input ever started, so
          the client cannot have acted on it. *)
  }
(** Where one attempt reports what {!outcome} carries. The last report wins. *)

val run :
  event_bus:Agent_core.Event_bus.t option ->
  keeper_name:string ->
  effect_cell:Effect_cell.t ->
  (result_scope:Eio.Switch.t ->
   recorder ->
   (Runtime_agent.run_result, Agent_core.Error.t) result) ->
  outcome
(** Runs one attempt in its own switch, inside
    {!Keeper_official_client_host.with_run_lifecycle_events}. The outcome keeps
    the reported receipts only when the attempt returns [Ok]. Its
    [effect_disposition] is what [effect_cell] reads when the attempt ends. *)
