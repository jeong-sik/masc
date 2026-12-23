(** The Librarian section of [/health?full=1]: the row the operator reads
    for each Keeper's Memory writer (RFC librarian-call-only-proposes §12.1,
    §12.3).

    Each row is read from what the writer holds ({!Librarian_writers.held})
    when the section is computed. [/health?full=1] answers from the full
    health snapshot, so its rows are as old as that snapshot's last refresh.
    Nothing is written to disk, so a restart shows the boot's rows. The rows
    carry closed tokens and numbers only. A slot is named by its declared id;
    no provider text, claim or answer goes in. The level is
    {!Librarian_level.level}. *)

(** A row for every writer the table holds and for every Keeper the
    registry holds, by Keeper name, with how many are at [error] and at
    [warn]. A row carries the writer's state, the alarms on and their level,
    where the Keeper's latest request started against the read end, what is
    unread, how far reading stands, the last asks, and Memory.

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
    it is on disk. The alarms, the request and the reading position stay in
    {!section_json}. *)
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

type row =
  { state : state
  ; available_acts : act list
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

(** [keeper_rows ~config] reads the writer table once and answers, for a
    Keeper name, the [writer] member of that Keeper's [keeper-memory-health]
    row (§12.3). One of three, told apart by ["kind"]:

    - ["writer"], with the same row {!section_json} carries for the Keeper
      under ["row"]: the writer the table holds, or the [booting] row of a
      registered Keeper whose writer is not made yet.
    - ["no_writer"]: the Keeper is not in the registry, so no writer is
      made for it (§11.1).
    - ["none_in_process"]: this process runs no writer table.

    Reading it makes no writer. The table and the registry are read when
    [keeper_rows ~config] is applied; each row is computed when the Keeper
    is asked for. *)
val keeper_rows : config:Workspace.config -> string -> Yojson.Safe.t

val keeper_rows_for_binding
  :  config:Workspace.config -> Keeper_memory_writers.binding -> string -> Yojson.Safe.t
(** Use the same table as the caller's snapshot and journal reads.
    Pass the binding captured for [config.base_path]. *)

type keeper_writer_status =
  | Keeper_writer_none_in_process
  | Keeper_writer_none
  | Keeper_writer_active of row

val keeper_row_for_binding
  :  config:Workspace.config
  -> Keeper_memory_writers.binding
  -> string
  -> keeper_writer_status
(** Typed projection matching {!keeper_rows_for_binding} for GraphQL readers.
    Reading it makes no writer. *)
