(** The Goal ledger producer
    ([docs/rfc/RFC-patchbay-stages-first-class-modules-across-bays.md] §7.3).

    It reads [goal_events.jsonl] from where it stopped
    ({!Patchbay_goal_source.read}), and hands each row that rings to the
    engine as a {!Patchbay_producer.Goal_recorded} event through
    {!Patchbay_runtime.emit_goal_row}. Then [goal:<id>.out.*] and
    [domain:goals.out.*] jacks ring.

    What it has read lives in its own file,
    {!Patchbay_runtime.goal_producer_file_path}: the cursor, what
    {!Patchbay_goal_source.route} carries for each Goal (its last outside
    move and its last review), and why the last pass stopped, if it did.
    The engine state holds none of these. A Goal leaves the file when a row
    leaves it Completed or Dropped. *)

type refused_row = {
  event_id : string;
  error : Patchbay_runtime.emit_error;
}

(** Why the last pass stopped. *)
type hold_reason =
  | Engine_refused_row of refused_row
      (** The engine refused this row's event. The cursor stands before it. *)
  | Ledger_unreadable of string
      (** The ledger could not be read, or changed between two reads of one
          step. *)
  | Pass_raised of string  (** The pass raised this exception. *)

type held = {
  reason : hold_reason;
  since : float;
      (** Unix seconds when the pass first stopped this way. A later stop on
          the same row, or of the same kind, keeps it. *)
}

type error =
  | File_unusable of string
      (** The producer's file cannot be read, locked or saved, or is not one
          this module writes. *)
  | Ledger_unusable of Patchbay_goal_source.error
      (** The ledger could not be read, or changed between two reads of one
          step. *)
  | Engine_refused of { event_id : string; error : Patchbay_runtime.emit_error }

val error_to_string : error -> string

val catch_up :
  config:Workspace.config ->
  ?now:float ->
  unit ->
  (Patchbay_engine.dispatched_effect list, error) result
(** Reads from the cursor to the end of the ledger. Returns what the engine
    dispatched for the rows it read, in ledger order.

    The ledger is read outside the producer file's lock. A row that rings
    nothing moves the cursor in memory only. A row that rings takes the lock,
    checks the file still holds what this pass read last, hands the row's
    event to the engine, and saves the file with the rows before it after
    the engine has saved its state. If another reader moved the file, the
    pass reads again from there. The end of the ledger saves the rows read
    since, if any.

    - No file: the producer saves its initial cursor just after the last
      complete line before routing any new row.
    - On a changed ledger, the next pass finds the last consumed line at its
      new offset. The pass resumes after that line. A missing or ambiguous
      anchor keeps the existing cursor until the ledger provides its lineage.
      An unreadable complete row similarly stays pending until repaired,
      and the rows after it wait with it.
    - A ledger missing where the cursor points keeps the cursor and stops
      the pass until the ledger is back.
    - Bytes after the last line break are not read.
    - A pass that finds no new row takes no lock of the producer's or the
      engine's, and writes nothing, unless the file held why an earlier pass
      stopped.

    [Engine_refused] stops the pass before the row: the file keeps the cursor
    there and holds the refusal ({!stopped}). The next pass reads that row
    again. [Ledger_unusable] stops the pass and the file holds why, if there
    is a file. [File_unusable] stops the pass without writing. A pass that
    reaches the end of the ledger clears what the file held, writing once if
    it held something.

    A server that stops between the engine's save and the producer's save
    reads that same event again. The engine retained the exact envelope and
    the delivery obligations it created. Each pass also offers outstanding
    requests to their receivers, even when the ledger has no new row. *)

(** Why the producer does not read on, as its file says. *)
type stopped =
  | Held of held
  | Unreadable of string
      (** Its file cannot be read or is not one this module writes. *)

val stopped : config:Workspace.config -> stopped option
(** [None] when there is no file yet or the last pass did not stop. Reads the
    file without its lock: what a reader sees, not what a pass decides by. *)

type t
(** The producer of one server. *)

val start : sw:Eio.Switch.t -> config:Workspace.config -> t
(** Forks the producer's fiber on [sw] and asks it for a pass at once. Every
    Goal ledger write ({!Goal_event_observation.subscribe}) asks for another;
    the subscription ends when [sw] does. A pass that fails is logged and the
    fiber waits for the next ask; a pass that raises is also noted in the
    file as {!Pass_raised}. *)

val wake : t -> unit
(** Asks the fiber for a pass. Never blocks and never yields. Asks that
    arrive while a pass runs are folded into one pass after it. *)
