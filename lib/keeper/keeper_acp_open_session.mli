(** Opens the session an ACP turn sends its prompt to, on a host that is
    already running: the one the Keeper's last turn settled, or a new one. *)

type settings =
  { skills_dirs : string list
  ; mode : string
  ; model : Runtime_acp_driver.model_selection
  ; effort : Llm_provider.Reasoning_effort.t option
  }

(** What the turn does when it cannot go on with its session. *)
type otherwise =
  | Fail
      (** It goes on in the middle of a request, and what it did there must not
          run again in a new session. *)
  | Start_over of
      { outgrown :
          Runtime_acp_connection.session_context option
          -> Keeper_acp_rollover.rollover option
          (** Whether a session that is still open has no room left. *)
      }

type resume =
  { session_id : string
  ; prompt : string  (** Only what that session does not hold yet. *)
  ; otherwise : otherwise
  }

type plan =
  | Start of Keeper_acp_start_range.t  (** With the history chosen for it. *)
  | Resume of resume

(** Why the turn begins a session. *)
type start_from =
  | Planned of Keeper_acp_start_range.t  (** It had none to go on with. *)
  | Outgrown of
      { session_id : string
      ; rollover : Keeper_acp_rollover.rollover
      }
  | Lost  (** The host cannot open its session again. *)

type turn =
  { host : Keeper_acp_host.host
  ; settings : settings
  ; claim : Keeper_official_client_claim.t
  ; response_clock : Keeper_official_client_attempt.Response_clock.t
  ; before_send : (unit -> (unit, string) result) option
  ; compose_start : start_from -> (Keeper_acp_start_range.opening, Agent_core.Error.t) result
  }

type opened =
  { session : Keeper_acp_session.t
  ; prompt : string
  ; sent : Keeper_official_client_host.transmitted_model_input
  ; on_ledger : Keeper_acp_start_ledger.sent_start option
        (** As in {!Keeper_acp_start_range.opening}. [None] for a session that went
            on: it was sent no range. *)
  }

val open_session : turn -> plan -> (opened, Agent_core.Error.t) result
(** A [Resume] keeps its session when the host still has it. The error of a refused session has told the claim what the turn
    failed of; an error of {!turn.compose_start} is returned as it is. *)

val close : Keeper_acp_host.pool_entry -> string -> unit
(** Tells the host that nobody goes on with this session. A host that cannot,
    or does not answer soon, is left alone. *)
