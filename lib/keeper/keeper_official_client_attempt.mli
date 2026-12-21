(** One official-client candidate attempt as the lane walk receives it.

    The official-client adapters (Antigravity, Claude Code, Codex, ACP)
    return this one outcome and record into this one effect cell. What makes a
    client's reading an effect stays in its adapter; how readings combine is
    decided here. *)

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
  (** The effect reading of one attempt. It starts at [No_effect_observed]. *)

  val create : unit -> t

  val attempted : t -> unit
  (** An effect-capable handler was entered. This replaces any weaker
      reading. *)

  val unobserved : t -> unit
  (** Effects may have run out of MASC's sight. Only [No_effect_observed]
      moves, to [Observation_unavailable]; [Effect_attempted] stays. *)

  val quiet : t -> unit
  (** The client's own durable record shows it did nothing outside its
      session. Only [Observation_unavailable] moves, back to
      [No_effect_observed]; [Effect_attempted] stays. *)

  val read : t -> Keeper_provider_attempt_effect.t
end

val fence_effect_capable_call :
  observe_effect_attempted:(unit -> unit) ->
  Keeper_official_client_host.dynamic_tool ->
  Keeper_official_client_host.dynamic_tool
(** The tool every official client calls MASC through. Entering it for an
    input its producer declares [Effect_possible] calls
    [observe_effect_attempted] before the handler runs: the handler may commit
    and then raise or be cancelled, so observing only its return would reopen
    a duplicate-effect window. An input declared [Read_only] cannot change the
    work and observes nothing (#53702). *)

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
  ; effect_cell : Effect_cell.t
  ; response_clock : Response_clock.t
  ; on_input_never_sent : unit -> unit
      (** The attempt failed and no write of the turn input ever started, so
          the client cannot have acted on it. *)
  }
(** Where one attempt reports what {!outcome} carries. The last report wins. *)

val run :
  event_bus:Agent_core.Event_bus.t option ->
  keeper_name:string ->
  (result_scope:Eio.Switch.t ->
   recorder ->
   (Runtime_agent.run_result, Agent_core.Error.t) result) ->
  outcome
(** Runs one attempt in its own switch, inside
    {!Keeper_official_client_host.with_run_lifecycle_events}. The outcome keeps
    the reported receipts only when the attempt returns [Ok]. *)
