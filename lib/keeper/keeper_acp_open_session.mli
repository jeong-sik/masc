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
  ; delivery : Keeper_official_client_host.resume_delivery
  ; resend : unit -> Keeper_official_client_host.resume_delivery
      (** Recompose without held receipts if reopening invalidates them. *)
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

type input =
  | Opening of Keeper_acp_start_range.opening
  | Delta of Keeper_official_client_host.resume_delivery
(** The input selected after opening the session. A failed resume may
    produce [Opening]. Only [Delta] carries a resume's block decisions. *)

type opened =
  { session : Keeper_acp_session.t
  ; input : input
  ; refresh : Runtime_acp_compaction.t -> Keeper_official_client_host.resume_delivery option
      (** At write admission, replace a delta invalidated by the session's
          compactions. An opening carries its own context. *)
  }

val open_session : turn -> plan -> (opened, Agent_core.Error.t) result
(** A [Resume] can reopen the session, roll over to a new one, or fail.
    Refusal details go to the claim. An error of {!turn.compose_start}
    returns directly. *)

val close : Keeper_acp_host.pool_entry -> string -> unit
(** Tells the host that nobody goes on with this session. A host that cannot,
    or does not answer soon, is left alone. *)
