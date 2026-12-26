(** The facts of a Keeper's row that are kept in memory beside a file that is
    not a [Dated_jsonl] store (RFC "Keeper row facts are kept in memory by
    their writers", section 3.2). The same bounded read supplies the newest turn and
    the last turn or tool activity in the Keeper's mixed event record.

    {1 The newest decision row}

    The value is what the record's reader answers from the file: the newest
    turn decision within the record's last
    {!decision_window_lines} lines and {!decision_window_bytes} bytes, and
    [None] when there is none or no file.

    The record is one file, [keepers/<name>.decisions.jsonl]. Its cell is
    found by the name the file system gives that file ({!File_system_named}),
    so two spellings of the file reach one cell.

    Who changes the file: [Keeper_types_support.append_decision_record]
    appends its rows and rotates it, from a Keeper's turn, and the Keeper's
    purge removes it. A turn and a purge run only in the process that holds
    the workspace's writer lease. So a value is kept only in a process that
    said {!Fact_cell.keep_in_this_process}; any other process reads the file
    every time. *)

val decision_window_bytes : int
(** How far back from the record's end its reader looks. *)

val decision_window_lines : int
(** How many of the record's last lines its reader looks at. *)

(** A missing or repeated field provides no identity, even if both
    occurrences of the same key carry the same value. *)
val unique_member : string -> Yojson.Safe.t -> Yojson.Safe.t option
val unique_string : string -> Yojson.Safe.t -> string option
(** A single nonblank string, preserving its exact bytes. *)

val turn_number : string -> Yojson.Safe.t -> int option
val trace_id : Yojson.Safe.t -> string option

val unique_time : string -> Yojson.Safe.t -> float option
(** A single numeric observation that can be rendered as UTC. An
    unreadable clock says nothing about the identity of its row. *)

val receipt_end : Yojson.Safe.t -> (float * string) option
(** Parsed [ended_at] and its original spelling, including any fraction.
    The storage time of a receipt is a separate observation. *)

type observation = private
  { turn : Yojson.Safe.t option
  ; activity : (float * int option) option
  }

val empty : observation

val observe_lines : on_invalid:(last:bool -> string option -> unit) -> string list -> observation
(** Read the bounded tail in file order. The newest turn or tool call
    with a recorded time supplies activity. Only a turn supplies an ID.
    [on_invalid] receives the parser's diagnostic for malformed JSON
    and [None] for a non-object. [last] marks the last line in the file. *)

val newest_decision
  :  path:string
  -> read:(unit -> (observation, 'e) result)
  -> (observation, 'e) Fact_cell.filled
(** The turn and activity of the record at [path]. A failed [read]
    must return an error so the next read can retry.

    In a process that keeps facts the value is the cell's when the cell is
    filled, and [read]'s otherwise, kept when the cell did not change during
    the read. In any other process [read] runs every time and nothing is
    kept: the answer is {!Fact_cell.Read_not_kept} or
    {!Fact_cell.Read_failed}. *)

type decision_row
(** A row of the record, checked and read. *)

val decision_row : string -> decision_row
(** Of the text that goes to disk, without its newline. Blank rows and literal
    line breaks raise [Invalid_argument]. *)

(** What an append did to the record's file besides adding the row. *)
type appended =
  | To_the_file_there
  | After_a_rotation
      (** The file that was there was renamed away or removed first, and the
          row went to a new file. *)

val appending_decision : path:string -> (unit -> decision_row * appended) -> unit
(** [appending_decision ~path append] runs [append], which adds one row and a
    newline to the record at [path] and gives that row back, and keeps the
    record's cell right around it. [append] makes the {!decision_row} before it
    changes the file: a text that is refused then rotates and changes nothing.

    The cell is seen before [append] runs and settled after it. A filled
    cell takes the row when the row is a turn decision that, with its newline,
    is at least one byte shorter than the reader's window: that is the
    newest row a read then finds. If the turn lacks a clock and could evict
    an earlier activity, or the row is not a turn, the next read fills
    both observations from the file.
    The cell is also forgotten when another append of the record
    settled first, when the file came to exist under another name than the
    cell was chosen by, and when [append] raises: the file may or may not
    have changed. The exception is raised again. *)

val decision_records_removed : unit -> unit
(** Decision records were removed by code other than {!appending_decision}.
    Every remembered name and every kept row goes: which records went is not
    looked at, and neither is whether the removal succeeded. *)

val belongs_to_trace : trace_id:string -> Yojson.Safe.t -> bool
(** Accept the current trace or a legacy row without a trace field.
    Reject empty, malformed and repeated fields. *)

type reference_turn =
  | Other_trace  (** The registered name belongs to another trace. *)
  | During of { number : int; started_at : float }
  | After of { number : int; ended_at : float }

val belongs_to_turn :
  trace_id:string ->
  reference:reference_turn option ->
  number_key:string ->
  observed_at:(Yojson.Safe.t -> float option) ->
  Yojson.Safe.t -> bool
(** Use the same observed Keeper turn for decisions, receipts and tool
    calls. An active turn admits only its own number. A completed turn
    excludes older ones. Only a missing or null number may use time in
    place of identity. A legacy row with no trace also needs the time. *)
