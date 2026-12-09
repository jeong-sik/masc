(** Rows of the Goal event ledger ([goal_events.jsonl]).

    A Goal write names the rows it adds with these values, and this module is
    the one place that spells a row's payload. A phase row reads on its own:
    it carries the phase the Goal moved to, the phase it left, the criterion
    revision, the actor with its kind, and the cause. The store fills the two
    phases and the revision from the commit, so a row cannot disagree with
    the Goal it describes. *)

(** Who asked for a lifecycle action or edited a criterion. The entry point
    decides it from the path the call came through, never from the name. *)
type caller =
  | Person of string
      (** The dashboard, the TUI, or an MCP client holding a person's
          credential. *)
  | Keeper of string
      (** A Keeper's own turn, or an MCP client holding a Keeper's
          credential. *)

(** Who moved the Goal, as a row records it. *)
type actor =
  | Caller of caller
  | Verification_run of string
      (** The application verifier. A completion proof names its
          verification run, a criterion review its request. *)

type proof_outcome =
  | Proven
  | Refuted of { reason : string }

(** Why the phase moved. Each cause names its own actor, so a verdict can
    only come from a verification run and a confirmation only from a
    person. *)
type cause =
  | Public_action of { action : Goal_phase.Public_action.t; by : caller }
  | Criterion_edit of { by : caller }
  | Proof_recorded of
      { verification_run_id : string
      ; request_id : string
      ; criterion : Goal_document.criterion
      ; evidence : string
      ; recorded_at : string
      ; outcome : proof_outcome
      }
  | Completion_confirmed of
      { operator_id : string
      ; request_id : string
      ; verification_run_id : string
      }

(** How a criterion review ended when its judgment was published. *)
type criterion_verdict =
  | Viable of { reason : string }
  | Needs_revision of { reason : string }
  | Deferred
      (** The reviewer gave no reasoned verdict. *)
  | Superseded
      (** The criterion changed before the judgment was published. *)

(** A row a Goal transaction adds. *)
type t =
  | Phase_changed of cause
  | Proof_reopened of { by : caller; previous_completion : Yojson.Safe.t }
      (** The proof a reopen archived, as the verification ledger encodes
          it. It precedes the reopen's phase row. *)
  | Criterion_reviewed of
      { request_id : string
      ; criterion_revision : string
      ; verdict : criterion_verdict
      }

val actor : cause -> actor

val actor_to_yojson : actor -> Yojson.Safe.t
(** [{"kind": "person" | "keeper" | "verification_run", "id": …}]. *)

val cause_to_string : cause -> string
(** The action name ({!Goal_phase.action_to_string}) for a lifecycle action,
    a verdict or a confirmation, and ["criterion_edit"] for an edit. *)

val phase_changed :
  previous:Goal_document.goal -> Goal_document.goal -> cause ->
  (Goal_document.event_kind * Yojson.Safe.t) option
(** The phase row of a commit that moved [previous] to the goal, or [None]
    when both share a phase: nothing moved. *)

val encode :
  previous:Goal_document.goal ->
  Goal_document.goal ->
  t ->
  (Goal_document.event_kind * Yojson.Safe.t, string) result
(** The event kind and payload of a row added by the commit that moved
    [previous] to the goal. A [Phase_changed] row is refused when both share
    a phase ({!phase_changed} is [None]): it would record a move that did not
    happen. *)

(** {1 Upsert rows}

    The store writes these itself when it creates or updates a Goal. *)

val created :
  by:caller -> store_version:int -> Goal_document.goal ->
  Goal_document.event_kind * Yojson.Safe.t

val updated :
  by:caller -> store_version:int -> Goal_document.goal ->
  Goal_document.event_kind * Yojson.Safe.t

val edited :
  by:caller -> previous:Goal_document.goal -> Goal_document.goal ->
  (Goal_document.event_kind * Yojson.Safe.t) option
(** The due date and priority the update changed, or [None] when it changed
    neither. *)
