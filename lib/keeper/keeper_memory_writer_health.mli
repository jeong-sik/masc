(** The Librarian section of [/health?full=1]: the row the operator reads
    for each Keeper's Memory writer (RFC librarian-call-only-proposes §12.1,
    §12.3).

    Each row is read from what the writer holds ({!Librarian_writers.held})
    when the section is computed, which is when [/health?full=1] is asked.
    Nothing is written to disk, so a restart shows the boot's rows. The rows
    carry closed tokens and numbers only. A slot is named by its declared id;
    no provider text, claim or answer goes in. The level is
    {!Librarian_level.level}. *)

(** A row for every writer the table holds and for every Keeper the
    registry holds, by Keeper name, with how many are at [error] and at
    [warn]. [status] grades current errors. A stopped store, a refusal at
    the bottom or a blocked input needs operator investigation. Other error
    observations are degraded without an action request. Warnings remain
    diagnostic. A later read uses the alarms still present then.
    A row carries the writer's state, the alarms on and their level,
    where the Keeper's latest request started against the read end, what is
    unread, how far reading stands, the last asks, and Memory.
    While [asking], [admitted_at_start] counts the slots in the declaration
    captured by the ask. [admitted_now] counts slots in the writer's held
    declaration or is null when absent. [about_lane_now] compares the full
    values with {!Librarian_level.lane_value_held_now}, including slot order,
    targets and windows. Counts say nothing about free seats or dispatch.
    An [unusable] slot of [last_read] includes [answer_rejection], the
    closed {!Librarian_answer.rejection_kind} without decoder details.

    ["request"] is {!Keeper_request_start.standing} against the view the row
    shows, one ["kind"] for each constructor: [behind] and [not_behind] with
    ["sends_from"], ["rows_before"], ["read_end"] and ["read_through"], the
    fields of {!Keeper_request_start.compared}, [not_comparable] with a
    ["cause"] that is one kind for each {!Keeper_request_start.unresolved}.
    W2 is on
    exactly when it is [behind]. It reads the turn log from the earlier of
    the read unit and the request's log end, to the end or the first
    [Reset].

    A registered Keeper whose writer is not made yet has the [booting] row:
    its first turn or the first pulse makes the writer (§8.6), and until
    then what is unread cannot be told (W1). Reading the section makes no
    writer.

    ["writers": "none_in_process"] when this process runs no writer table:
    a CLI or the TUI. *)
val section_json : config:Workspace.config -> Yojson.Safe.t

(** What a reader that draws a Keeper's writer needs from a row: the state, the
    acts the operator may take, and, for a stopped store, the snapshot file as
    it is on disk. Alarms and backlog status are from this same observation.
    The request and the reading position stay in {!section_json}. *)
type act =
  | Act_resume
  | Act_adopt
  | Act_restart_reading
  | Act_skip_item
  | Act_skip_line

type state =
  | State_booting
  | State_retired
  | State_idle
  | State_asking
  | State_resting
  | State_refused_at_bottom
  | State_stopped of string  (** Why it stopped, in the words the Memory tools use. *)

type snapshot_file =
  | Snapshot_present of
      { sha : string
      ; bytes : int
      }
  | Snapshot_fault of Librarian_snapshot_fault.t

(** [Check_failed] includes an unreadable line or an unannounced reset.
    It keeps the same conservative alarm as [Pending]. [Paused] has
    readable work but automatic extraction is off. *)
type backlog =
  | No_open_store
  | Caught_up
  | Paused
  | Pending
  | Check_failed
[@@deriving enumerate]

type row =
  { state : state
  ; alarms : Librarian_level.alarm list
  ; backlog : backlog
  ; has_lane : bool option
      (** A declared model lane, not its current capacity.
          [None] before boot and after retirement. *)
  ; available_acts : act list
  ; pending_molt : Librarian_lifecycle.molt_trigger option
      (** The label the next molt ask will carry. *)
  ; pending_molt_categories : Keeper_memory_os_types.category list
      (** The categories a molt still has to go through one by one. *)
  ; snapshot_file : snapshot_file option  (** Present only for a stopped store. *)
  }

type section =
  | Section_none_in_process
  | Section_running of
      { error_count : int
      ; warn_count : int
      ; keepers : (string * row) list
      }

(** {!section_json} as values: the same rows, in the same order, counted at
    the same levels. Only the Keepers [visible] accepts are listed and
    counted, so a caller who may not read a Keeper learns neither its row nor
    that it raised an error or a warning. *)
val section : visible:(string -> bool) -> config:Workspace.config -> section

(** The words the rows above carry for an alarm, a state and an act. *)
val alarm_token : Librarian_level.alarm -> string

val state_token_of : state -> string

val act_token : act -> string

(** The acts and the held molt requests of a row, as fields of its JSON. *)
val acts_field : row -> string * Yojson.Safe.t

val molt_fields : row -> (string * Yojson.Safe.t) list

(** The writer of one Keeper. *)
type keeper_writer =
  | Keeper_writer_none_in_process  (** This process runs no writer table. *)
  | Keeper_writer_none
      (** The Keeper is not in the registry, so no writer is made for it (§11.1). *)
  | Keeper_writer_active of row
      (** The writer the table holds, or the [booting] row of a registered
          Keeper whose writer is not made yet. *)

(** Reading it makes no writer. The table and the registry are read when the
    binding is applied; each row is computed when the Keeper is asked for.
    Pass the binding captured for [config.base_path], so the answer is about
    the same table as the caller's snapshot and journal reads. *)
val keeper_writer
  :  config:Workspace.config -> Keeper_memory_writers.binding -> string -> keeper_writer

val keeper_writer_row : keeper_writer -> row option

(** ["none_in_process"], ["no_writer"] or ["writer"]. *)
val keeper_writer_kind : keeper_writer -> string
