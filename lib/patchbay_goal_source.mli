(** The Goal ledger as the patchbay reads it
    ([docs/rfc/RFC-patchbay-stages-first-class-modules-across-bays.md] §7.3).

    {!read} takes one step through [goal_events.jsonl] from a cursor: the
    next complete row, or the end. A step reads the line before its cursor
    and the lines after it, one locked read at a time; no line before that
    one is read. {!route} says what a row rings. Neither function touches
    the patchbay engine: the Goal producer keeps the cursor in its own file
    and hands the signal to the engine. *)

(** {1 The cursor} *)

(** How far the Goal ledger producer has read [goal_events.jsonl]
    ([docs/rfc/RFC-patchbay-stages-first-class-modules-across-bays.md] §7.3).

    A cursor stands after a complete line and holds that line's sha256, so
    the next read can tell the file it left from a file that was cut,
    replaced or restored. Every line has one, readable or not. *)
module Cursor : sig
  type t =
    | Start_of_file
        (** The ledger held no complete line when the producer started: the
            next read begins at its first byte. *)
    | After_line of { position : int; line_sha256 : string }
        (** Just after the line that ends at byte [position] with its line
            break; [line_sha256] is the hex sha256 of that line without the
            break. *)

  val after_line : position:int -> string -> t
  (** The cursor just after a line that ends at [position], from the line's
      text without its break. *)

  val equal : t -> t -> bool

  val to_string : t -> string
  (** For errors and logs. *)

  val to_yojson : t -> Yojson.Safe.t
  (** [{"kind":"start_of_file"}] or
      [{"kind":"after_line","position":<int>,"line_sha256":<string>}]. *)

  val of_yojson : Yojson.Safe.t -> (t, string) result
  (** The inverse of {!to_yojson}. Another kind, a missing, extra or repeated
      field, a position below 1 or a blank digest is [Error]: a line ends with
      its break, so a cursor after one stands at byte 1 or later. *)
end

(** {1 Reading} *)

(** What one locked read of the ledger answers for a byte offset [from]. *)
type window =
  | No_ledger  (** The file does not exist. *)
  | Window of {
      length : int;  (** The file's length in bytes. *)
      rows_end : int;  (** Just after the last line break: the complete rows end here. *)
      starts_row : bool;
          (** [from] is 0, or lies within the complete rows just after a
              line break. *)
      previous_row : (int * string) option;
          (** When asked for, the row that ends at [from]: where it starts
              and its text without the line break. *)
      next_row : (string * int) option;
          (** The complete row that starts at [from]: its text without the
              line break, and the offset just after it. *)
    }

type error =
  | Ledger_unreadable of string
  | Ledger_missing of { cursor : Cursor.t }
      (** The file is gone although the cursor stands after a row of it. *)
  | Cursor_past_end of { position : int; length : int }
      (** The ledger is shorter than the cursor: it was cut, or restored
          from an older copy. *)
  | Cursor_off_row of { cursor : Cursor.t; found : string }
      (** The cursor no longer stands just after the row it names: the file
          was replaced or rewritten. *)
  | Ledger_moved of { position : int }
      (** The file changed between two locked reads of one step. *)
  | Malformed_row of { position : int; detail : string }
      (** A complete row at the cursor could not be decoded. It has not
          been consumed. *)

val error_to_string : error -> string

val signal_phase : Goal_phase.Kind.t -> Patchbay_signal.goal_phase
(** The phase a cable's filter and a condition name for a Goal's phase. *)

type window_reader = from:int -> with_previous:bool -> (window, error) result

val ledger_window : path:string -> window_reader
(** Reads [path] under its private JSONL lock
    ({!Fs_compat.read_private_jsonl_window_locked_result}): at most the row
    before [from] and the one row after it. *)

type step =
  | Row of { row : Goal_event_row.ledger_row; after : Cursor.t (** Just after [row]. *) }
  | End of { cursor : Cursor.t (** Where the next read starts. *) }

val start : window_reader -> (Cursor.t, error) result
(** Where a producer without a cursor starts: just after the last complete
    line, or [Start_of_file] when there is none. Rows written before the
    producer first ran never ring. *)

val relocate : path:string -> Cursor.t -> (Cursor.t, error) result
(** Find the last consumed line at its new byte offset after a ledger is
    replaced or its consumed prefix is removed. The complete lines are
    scanned in one locked snapshot. A missing or repeated anchor cannot
    establish where processing should resume. *)

val read : window_reader -> Cursor.t option -> (step, error) result
(** [None] is a producer that has no cursor yet: the answer is [End] at
    {!start}.

    From a cursor, the line before it must still be the line it holds
    ([Cursor_off_row] otherwise), and the cursor may not lie past the file's
    end ([Cursor_past_end]). Bytes after the last line break are not read.

    An unreadable complete row returns [Malformed_row] at its starting
    offset. *)

(** {1 Routing} *)

(** The Goal facts the ledger producer rings: the move its
    {!Patchbay_producer.Goal_recorded} event carries. *)
type goal_fact = Patchbay_producer.goal_move =
  | Phase_moved of Patchbay_signal.goal_phase
      (** Rings [out.phase_changed] and the port of the phase moved to. *)
  | Criterion_reviewed  (** Rings [out.criterion_reviewed]. *)

(** How a criterion review that judged the Goal's criterion ended. A
    superseded review judged another criterion and has no verdict here. *)
type review_verdict = Verdict_viable | Verdict_needs_revision | Verdict_deferred

val review_verdict_to_string : review_verdict -> string
(** The ledger's spelling: [viable], [needs_revision], [deferred]. *)

val review_verdict_of_string : string -> review_verdict option
val equal_review_verdict : review_verdict -> review_verdict -> bool

(** Where a Goal's criterion stands, as its revision digest counts it. *)
type review_standing =
  | Not_reviewed  (** No review of this criterion revision has ended. *)
  | Reviewed of review_verdict  (** How the last one ended. *)

type last_review = {
  criterion_revision : string;  (** The criterion the review judged. *)
  verdict : review_verdict;
}

(** What the producer carries for one Goal from row to row. *)
type measurement = { measured_criterion : string; content_digest : Agent_core_sha256.t }

type memory = {
  last_measurement : measurement option;
  outside_move : string option;
      (** The [event_id] of the last phase row a person or a service wrote. *)
  last_review : last_review option;  (** The last review that judged a criterion. *)
}

val no_memory : memory
(** A Goal the producer has not seen move from outside or be reviewed. *)

val review_standing : memory -> criterion_revision:string -> review_standing
(** [Reviewed] when the last review judged [criterion_revision]. *)

type signal = {
  event_id : string;  (** The row's own [event_id]. *)
  goal_id : string;
  recorded_at : float;
      (** The row's [recorded_at]: when the move happened, however late the
          producer routes it. *)
  fact : goal_fact;
  revision_digest : string;
      (** The [Goal_ref.revision_digest] of the Goal after the row, from
          the row and the memory before it. *)
  actor : string option;
      (** The Keeper whose own act the row records. [None] for a person, a
          service, a verification run or a criterion review: a cable that
          excludes its actor compares this with Keeper names, and a person
          who shares a Keeper's name must not hold that Keeper back. *)
}

(** What the producer keeps for the Goal after a row. *)
type next_memory =
  | Remember of memory
  | Forget
      (** The row left the Goal Completed or Dropped. A reopen starts again
          from {!no_memory}. *)

type routed = {
  signal : signal option;
      (** [None] for a row the producer reads past: creation, update, edit,
          proof reopen and measurement rows, and a superseded review, which
          judged a criterion the Goal no longer has. *)
  memory : next_memory;
}

val route : memory:memory -> Goal_event_row.ledger_row -> routed
(** [memory] is the Goal's before the row. A phase row written by a person
    or a service becomes its outside move. A Keeper, a verification run or a
    criterion review is part of the loop and leaves it. A review that is not
    superseded becomes its last review.

    A phase row is routed by the phase it moved to. A criterion edit on a
    suspended Goal changes only its restore target, and its row rings the
    suspension port again. *)

val revision_digest :
  goal_id:string ->
  phase:Goal_phase.t ->
  criterion_revision:string ->
  outside_move:string option ->
  review:review_standing ->
  string
(** [sha256] over the five values, each length-prefixed. Moves inside the
    loop that come back to the same phase with the same review give the same
    digest. An outside move or a review that ends another way changes it. *)
