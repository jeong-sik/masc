(** A Keeper's turn log on disk
    (RFC librarian-call-only-proposes §5.2): read the tail, append at the end
    that was read.

    Every append reads the tail first and names the end offset it read. An
    append whose end offset is no longer the end writes nothing, and the
    caller reads the tail again. So two writers cannot both append after the
    same line, and a writer never decides from a tail that has moved.

    Nothing is kept in memory between calls.

    The tail is taken in two locked reads: where the rows end, then the rows
    before that end. Another append may land between them or after them. The
    tail is then older than the file, and the append at its end is refused
    as {!End_moved}. *)

val path_for_keepers_dir : keepers_dir:string -> keeper_id:string -> string

(** The [Opened] line that no [Closed] follows. *)
type open_turn =
  { opened : int (** Byte offset of the [Opened] line. A [Closed] names it. *)
  ; turn_ref : Ids.Turn_ref.t
  ; baseline : Keeper_turn_log.mark
  ; reset_since : bool
  (** A [Reset] follows the [Opened]. What was closed since is then not this
      turn's to claim. *)
  }

type tail =
  | Nothing_written
  (** No file, or no complete line. A fragment an append left behind is not a
      line. An append at offset 0 cuts it. *)
  | Written of
      { rows_end : int (** Just past the last complete line. Append here. *)
      ; point : Keeper_turn_log.mark (** Where the next unit starts. *)
      ; open_turn : open_turn option
      ; last : Keeper_turn_log.line
      }

type undecodable =
  | Not_json
  | Malformed of Keeper_memory_os_types.wire_error

type read_error =
  | Read_failed of
      { path : string
      ; detail : string
      }
  | Row_undecodable of
      { offset : int
      ; reason : undecodable
      }
  (** A line the tail needs does not decode. The writer does not guess what it
      was: it appends nothing until the line is dealt with. *)
  | Log_start_missing (** There are lines and none of them starts the log. *)
  | Moved_while_reading
  (** The second read did not find the rows the first one ended at: the file
      was cut or replaced in between, or the rows were not handed over one by
      one from the end. No offset from this read is to be trusted. *)

val read_error_to_string : read_error -> string

(** Reads back from the end only as far as it must: to the last line that
    ends a unit and to the last [Opened] or [Closed]. In a file the writing
    rules produced that is a few lines. *)
val read_tail : string -> (tail, read_error) result

(** The identity and end of a nonempty turn log with a readable
    tail. Trailing fragments are outside the request boundary. *)
val read_for_request : string -> ((Keeper_turn_log.Log_id.t * int) option, read_error) result

(** Samples the log id from the same first window as the end offset.
    A nonempty log must have a readable [Log_started]. A new file uses
    [new_log_id]. An offset from another log never identifies a turn. *)
val read_for_append
  :  new_log_id:Keeper_turn_log.Log_id.t
  -> string
  -> (Keeper_turn_log.Log_id.t * tail, read_error) result

(** The line that ended the last unit a tail names, the one its [point]
    comes from. *)
type unit_end =
  | Log_began
  | Turn_closed of Keeper_turn_log.outcome
  | History_reset

val read_tail_and_unit_end : string -> (tail * unit_end option, read_error) result
(** {!read_tail} and, from the same read, the line that ended its last unit.
    [None] exactly when nothing is written. An [Opened] does not end a unit,
    so a turn admitted after that line reads the same end. *)

(** Whether the turn that opens next continues a turn that rolled over at the
    input limit (RFC turn-rolls-over-when-one-turn-overflows-the-window,
    D4). *)
type continuation =
  | Continues_a_rolled_over_turn
  | No_rolled_over_turn

val continuation : trace_id:string -> tail -> unit_end option -> continuation
(** [Continues_a_rolled_over_turn] when the last unit on [trace_id] ended with
    a [Closed] whose outcome is [Rolled_over]. A later [Closed] or [Reset],
    another trace, or nothing written says [No_rolled_over_turn]. *)

(** The line that starts the log. It is the first line, at offset 0. *)
type start =
  { id : Keeper_turn_log.Log_id.t
  ; at : float
  ; mark : Keeper_turn_log.mark
  }

(** Reads the first line only. [None] when there is no file or no complete
    line. A first line that is not a [Log_started] is {!Log_start_missing}. *)
val read_start : string -> (start option, read_error) result

type scanned =
  { at : int (** Byte offset of the line. *)
  ; past : int (** Just past the line's line break: where the next line starts. *)
  ; row : string
  (** The line's bytes without its line break: what [line] was decoded
      from. They say which bytes the line is, as their hash does. What the
      line says is read from [line], not from them. *)
  ; line : (Keeper_turn_log.line, undecodable) result
  (** A line that does not decode is given as such and does not end the
      scan. *)
  }

(** How many lines one locked read takes. An append waits for one such read
    at most. *)
val scan_window_rows : int

(** Every complete line from the first, in order. No file is no line. The
    lines decode as {!Private_jsonl_scan.fold_decoded} decodes rows; [f]
    runs on the caller. *)
val fold
  :  string
  -> init:'acc
  -> f:('acc -> scanned -> 'acc)
  -> ('acc, Private_jsonl_scan.error) result

(** The lines from the one that starts at [from], in order, until [f] stops
    ({!Private_jsonl_scan.fold_from_decoded}). The lines before [from] are
    not read: a reader that saved where it stopped reads on from there. *)
val fold_from
  :  string
  -> from:int
  -> init:'acc
  -> f:('acc -> scanned -> ('acc, 'stop) Private_jsonl_scan.step)
  -> (('acc, 'stop) Private_jsonl_scan.folded, Private_jsonl_scan.from_error) result

(** A validated log start, its original bytes including the newline, where
    the complete lines end and the file length, observed under the same
    lock. *)
type reader = private
  { path : string
  ; start : start
  ; prefix : string
  ; rows_end : int
  ; length : int
  }

val read_for_scan : string -> (reader option, read_error) result

(** Check [reader]'s first line under each window's lock before decoding.
    Appends are allowed. The loss of a required first row reports a lost
    position and the length from the same window. *)
val scan_from
  :  reader
  -> from:int
  -> require_row:bool
  -> init:'acc
  -> f:('acc -> scanned -> ('acc, 'stop) Private_jsonl_scan.step)
  -> (('acc, 'stop) Private_jsonl_scan.folded, Private_jsonl_scan.from_error) result

(** The lines before [reader.rows_end], the last one first, until [f] stops
    ({!Private_jsonl_scan.fold_back_decoded}). Lines appended since the reader
    was made are not read. *)
val scan_back
  :  reader
  -> init:'acc
  -> f:('acc -> scanned -> ('acc, 'stop) Private_jsonl_scan.step)
  -> (('acc, 'stop) Private_jsonl_scan.folded, Private_jsonl_scan.error) result

(** Revalidate a row before reporting a broken reference or passing
    the row. The predicate sees the same bytes as [scanned.row]. *)
val confirm_row
  :  reader
  -> at:int
  -> past:int
  -> matches:(string -> bool)
  -> (unit, Private_jsonl_scan.error) result

(** Only {!End_moved} is worth reading the tail again for at once. After the
    other two the caller writes no line for this event; whoever writes next
    reads the tail afresh. *)
type append_error = Private_jsonl_tail.append_error =
  | End_moved of
      { expected : int
      ; actual : int
      }
  (** The rows no longer end where the caller read them to end. Nothing was
      written. [actual] is the length of the file. It equals [expected] when
      the file was replaced by one of that length that ends in a fragment. *)
  | Directory_unavailable of
      { path : string
      ; detail : string
      }
  | Write_failed of
      { path : string
      ; detail : string
      }

type appended =
  { new_end : int
  ; last_at : int
  (** Byte offset of the last line appended. An admission's [Opened] is the
      last line of its append, and the turn's [Closed] names this offset. *)
  }

(** Appends one or more lines in one write: all of them land or none does.
    [at_end] is [rows_end] of the tail the caller read, or [0] for
    [Nothing_written]. *)
val append
  :  path:string
  -> at_end:int
  -> Keeper_turn_log.line * Keeper_turn_log.line list
  -> (appended, append_error) result
