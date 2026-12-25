(** Rows of the Goal event ledger ([goal_events.jsonl]).

    A Goal write names the rows it adds with these values, and this module is
    the one place that spells a row's payload. A phase row reads on its own:
    it carries the phase the Goal moved to, the phase it left, the criterion
    revision, the actor with its kind, and the cause. The store fills the two
    phases and the revision from the commit, so a row cannot disagree with
    the Goal it describes. *)

(** Who asked for a lifecycle action, edited a criterion or recorded a
    measurement. The entry point
    decides it from the credential the call came with: its role, its
    principal, and whether a Keeper meta file names its owner. *)
type writing_turn = {
  keeper : string;
  turn : Ids.Turn_ref.t;
  prior_roots : Patchbay_causes.causal_root list;
}
type measurement_work = {
  origin : writing_turn;
  revision : Agent_core_sha256.t;
  changed_content : bool;
}

type caller =
  | Person of string
      (** A credential of a human principal that no Keeper owns: the
          dashboard, the TUI, or an MCP client. *)
  | Keeper of string
      (** A Keeper's own turn, or a Worker credential whose owner a Keeper
          meta file names. *)
  | Service of string
      (** A credential of a service principal that no Keeper owns. Only an
          entry point that knows the authenticated principal can tell; an
          MCP call whose transport passes no authenticated caller reads its
          principal as a person. *)

val caller_id : caller -> string
val caller_of_payload : Yojson.Safe.t -> (caller, string) result
(** The person, Keeper or service in a committed measured row's actor field. *)

type proof_outcome =
  | Proven
  | Refuted of { reason : string }

(** Why the phase moved. Each cause names its own actor, so a verdict can
    only come from a verification run (its id) and a confirmation only from
    a person (the operator). A row writes the actor as
    [{"kind": "person" | "keeper" | "service" | "verification_run", "id": …}]
    and the cause as the action name ({!Goal_phase.action_to_string}) or
    ["criterion_edit"]. A criterion review row names its request with the
    kind ["criterion_review"]. *)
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
      (** The row also names the Goal's phase at the commit, so a reader
          knows the revision the review left without reading goals.json. *)
  | Measured of
      { measurement_id : string
      ; criterion_revision : string
      ; observed_value : string
      ; evidence : string
      ; by : caller
      ; recorded_at : string
      ; work : measurement_work option
      }
      (** One observation as the measurement store recorded it. The store
          keeps only the latest per Goal; the ledger keeps every one. *)

val measurement_work_of_payload : Yojson.Safe.t -> (measurement_work option, string) result
(** Decode and verify the evidence bound by the primary Goal commit. An older
    measurement has no recorded originating turn. *)

val measurement_content_revision :
  goal_id:string -> criterion_revision:string -> observed_value:string -> evidence:string ->
  Agent_core_sha256.t
(** Content identity shared by the writer and ledger consumers; recorded time and row identity are excluded. *)

val measurement_evidence_reference : string -> (string, string) result
(** Trim and validate the reference used by the measurement writer, snapshot and ledger. *)

val phase_changed :
  previous:Goal_document.goal -> Goal_document.goal -> cause ->
  (Goal_document.event_kind * Yojson.Safe.t) option
(** The phase row of a commit that moved [previous] to the goal, or [None]
    when both share a phase: nothing moved. *)

val encode :
  previous_measurement_bound:int ->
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

(** {1 Reading the ledger back}

    A line of [goal_events.jsonl] read with the spellings this module writes.
    The rows a reader acts on keep the fields it needs; the others name their
    kind only. *)

(** Who a row says acted. *)
type actor_kind =
  | Person_actor
  | Keeper_actor
  | Service_actor
  | Verification_run_actor
  | Criterion_review_actor

(** How a criterion review ended, as its row names it. *)
type review_outcome =
  | Review_viable
  | Review_needs_revision
  | Review_deferred
  | Review_superseded
      (** The criterion changed before the judgment was published: the row
          names the criterion that was judged, not the Goal's. *)

val review_outcome_to_string : review_outcome -> string
(** The row's [verdict] spelling. *)

type recorded =
  | Created_recorded
  | Updated_recorded
  | Edited_recorded
  | Proof_reopened_recorded
  | Measured_recorded of { criterion_revision : string; observed_value : string; evidence : string }
  | Phase_recorded of
      { phase : Goal_phase.t  (** The phase the Goal moved to. *)
      ; criterion_revision : string
      ; actor_kind : actor_kind
      ; actor_id : string
      }
  | Criterion_reviewed_recorded of
      { phase : Goal_phase.t  (** The Goal's phase when the review ended. *)
      ; criterion_revision : string  (** The criterion the review judged. *)
      ; outcome : review_outcome
      }

type ledger_row = {
  event_id : string;
  goal_id : string;
  recorded_at : float;
      (** The row's [ts] in Unix seconds: when the Goal store committed it. *)
  recorded : recorded;
  measurement_work : measurement_work option;
}

val is_text_value : string -> bool
(** Whether a string may stand as a row's text field, such as
    [criterion_revision]: it is not blank. {!ledger_row_of_line} reads text
    fields by it. *)

val is_row_id : string -> bool
(** The rule {!ledger_row_of_line} holds a row's [event_id] and [goal_id]
    to. *)

type measurement_commit = {
  criterion_revision : string;
  observed_value : string;
  evidence : string;
  by : caller;
  recorded_at : string;
  work : measurement_work option;
  previous_bound : int option;
}

type commit_evidence =
  | Supporting_row
      (** An edit accompanies an updated Goal snapshot and an archived
          proof accompanies a reopen phase move. Neither owns a revision. *)
  | Other_goal_write
  | Measurement_write of measurement_commit

val commit_evidence : Goal_document.pending_event -> (commit_evidence, string) result
(** Decode the committed payload for both snapshot delivery and recovery.
    [work = None] names no Keeper turn. A [previous_bound] certifies the
    intervening revisions, with [None] making no such claim. *)

val ledger_row_of_line : string -> (ledger_row, string) result
(** One complete line, without its line break. [Error] says why the line is
    not a ledger row: not JSON, not a Goal event envelope, a [ts] that is not
    an RFC 3339 time, or a phase or review row without the fields above. *)
