(** Opens the session an ACP turn sends its prompt to, on a host that is
    already running: the one the Keeper's last turn settled, or a new one. *)

type settings =
  { skills_dirs : string list
  ; mode : string
  ; model : Runtime_acp_driver.model_selection
  ; effort : Llm_provider.Reasoning_effort.t option
  }

type resume =
  { session_id : string
  ; prompt : string  (** Only what that session does not hold yet. *)
  }

(** Why the turn begins a session. *)
type start_from =
  | Planned  (** It had none to go on with. *)
  | Outgrown  (** The session it would go on with has no room left. *)
  | Lost  (** The host cannot open that session again. *)

type turn =
  { host : Keeper_acp_host.pool_entry
  ; settings : settings
  ; claim : Keeper_official_client_claim.t
  ; response_clock : Keeper_official_client_attempt.Response_clock.t
  ; before_send : (unit -> (unit, string) result) option
  ; leave_host : unit -> unit  (** Ends a host no later turn can use. *)
  ; must_resume : bool
      (** The turn goes on in the middle of a request, so what it did there
          must not run again in a new session. *)
  ; outgrown : session_id:string -> Runtime_acp_connection.session_context option -> bool
  ; compose_start : start_from -> (Keeper_acp_prompt.start, Agent_core.Error.t) result
  }

type opened =
  { session : Keeper_acp_session.t
  ; prompt : string
  ; sent : Keeper_official_client_host.transmitted_model_input
  }

val open_session : turn -> resume option -> (opened, Agent_core.Error.t) result
(** [None] begins a session. A [resume] keeps its session when the host still
    has it, and otherwise begins one unless the turn {!turn.must_resume}. An
    error has told the claim what the turn failed of. *)

val close : Keeper_acp_host.pool_entry -> string -> unit
(** Tells the host that nobody goes on with this session. A host that cannot,
    or does not answer soon, is left alone. *)
