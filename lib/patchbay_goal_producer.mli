(** The Goal ledger producer
    ([docs/rfc/RFC-patchbay-stages-first-class-modules-across-bays.md] §7.3).

    It reads [goal_events.jsonl] from where it stopped, one row at a time
    ({!Patchbay_goal_source.read}), and hands each row that rings to the
    engine as a {!Patchbay_producer.Goal_recorded} event through
    {!Patchbay_runtime.emit_trigger}. Then [goal:<id>.out.*] and
    [domain:goals.out.*] jacks ring.

    What it has read lives in its own file,
    {!Patchbay_runtime.goal_producer_file_path}: the cursor, and for each Goal
    the [event_id] of the last phase row a person or a service wrote. The
    engine state holds neither. *)

val catch_up :
  config:Workspace.config ->
  ?now:float ->
  unit ->
  (Patchbay_engine.dispatched_effect list, string) result
(** Reads from the cursor to the end of the ledger. Returns what the engine
    dispatched for the rows it read, in ledger order.

    Each row is one step. The ledger is read before the step takes the
    producer file's lock. Under the lock the step checks the file still
    holds the cursor it read from; if another reader moved it, the step
    reads again from there. Then it hands the row's event to the engine, and
    saves the file after the engine has saved its state. A row the producer
    reads past moves the cursor without an event.

    - No file: the producer starts after the last complete line, so rows
      written before it first ran never ring.
    - A cursor that no longer follows its line, stands past the end, or names
      a ledger that is gone: logged once, and the cursor moves to the
      ledger's end. Rows before that end never ring.
    - Bytes after the last line break are not read.

    [Error] stops the pass and leaves the cursor before the row it could not
    hand on: the ledger could not be read or changed between two reads, the
    file is not one this module writes, or the engine refused the event. The
    file is not rewritten. The next pass reads that row again.

    A server that stops between the engine's save and the file's save reads
    the row again too. The engine's Sample & Hold then sees the Goal revision
    it already holds on each cable and does not wake the Keeper again. *)

type t
(** The producer of one server. *)

val start : sw:Eio.Switch.t -> config:Workspace.config -> t
(** Forks the producer's fiber on [sw] and asks it for a pass at once. Every
    Goal ledger write in [config]'s workspace
    ({!Goal_event_observation.subscribe}) asks for another; the subscription
    ends when [sw] does. A pass that fails is logged and the fiber waits for
    the next ask. *)

val wake : t -> unit
(** Asks the fiber for a pass. Never blocks and never yields. Asks that
    arrive while a pass runs are folded into one pass after it. *)
