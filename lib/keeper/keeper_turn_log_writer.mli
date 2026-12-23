(** Which lines a Keeper's turn path appends, and when
    (RFC librarian-call-only-proposes §5.2, the table).

    A pure decision. The tail that was read, where the head ends now and
    what is happening give the lines to append in one write. The caller reads
    the tail, asks, appends at the end it read, and asks again if the end had
    moved.

    Three things hold for every order of admissions, saves, endings, kills,
    lost appends and replaced heads. A test enumerates the orders:

    - the lines are in the one order a reader accepts;
    - every message a head held closed after the log started is named by
      exactly one slice, in order, once a [Closed] follows it;
    - a message is in a turn's [own] exactly when the log showed that turn
      open on this head when the message was closed.

    This module judges the Agent-Core history only: the trace and the count
    of closed messages. The other stores of a mark are carried as given,
    apart from the ones a reset says its path changes. *)

(** How a turn that reached its end ended. A turn nothing closed is closed by
    the next admission or the next process start, with an outcome of its
    own. *)
type ending = Keeper_turn_log_laws.Settlement.Label.outcome =
  | Completed
  | Errored
  | Cancelled
  | Save_failed
  | Stale_save
  | Rolled_over
      (** The closing save left the last round open (RFC
          turn-rolls-over-when-one-turn-overflows-the-window, D4). *)

(** What a turn's admission left in the log. The turn carries it to its end. *)
type admitted =
  | Recorded of { log_id : Keeper_turn_log.Log_id.t; opened : int; turn_ref : Ids.Turn_ref.t }
  (** The file id, turn reference and byte offset of this turn's [Opened].
      An old offset cannot authorize a finish in a new file or after
      another turn has opened at that offset following a cut. *)
  | Not_recorded (** The tail was not read or the append failed. *)

type event =
  | Admit of
      { turn_ref : Ids.Turn_ref.t
      ; runtime : string
      ; task : Keeper_turn_log.task_evidence
      ; stimuli : Keeper_turn_log.stimulus list
      }
  (** The last line of the plan is the turn's [Opened]. *)
  | Finish of
      { admitted : admitted
      ; ending : ending
      }
  | Process_start (** After checkpoint tail recovery, before any turn. *)
  | Reset of
      { cause : Keeper_turn_log.announced
      ; after : Keeper_turn_log.mark -> Keeper_turn_log.mark
      (** The mark once the path has changed its stores, from the mark
          before. Only the stores the path changes differ. *)
      }
  (** A product path is about to shrink or change the head
      ({!Keeper_turn_log_reset}). The last line of the plan is the
      [Announced] reset: [before] is [now], [after] is [after now], and
      [closed_before] names what was closed since the last unit, so the
      messages the path drops are named before they go. An open turn is left
      open: its [Closed] then names nothing as its own. *)

(** [now] is where the stores end and [covered] is the closed turns of the
    same head. Open messages are not counted: a message is named by the
    first unit after the save that closed it. An admission leaves the head's
    open messages to its turn. When the last [Opened] is open at a process
    start, the caller ({!Keeper_turn_log_process_start}) closes them before
    it reads. A head that does not decode counts as an
    empty head on its trace. [log_id] is the id returned by
    {!Keeper_turn_log_store.read_for_append} with this tail.

    An empty list means there is nothing to append. A turn whose [Opened] is
    not the open one in the log ends without a line, and what it closed
    belongs to the next unit.

    {b A replaced head.} Compare the head with the last unit and, until
    the next reset, with the open turn's baseline. A different trace or
    fewer closed messages than either observation leaves a gap. The plan then starts with an [Unannounced] reset whose
    [after] is the empty mark of the head's trace. So the next unit names
    every closed message the head holds, from the first one: nothing a turn
    closed on the new head is skipped. The price is that a head that was cut
    short, with its front kept, has that front named a second time. A
    replacement on the same trace that already reaches both counts
    is indistinguishable from an append by these observations alone.

    With [now] and [covered] taken from one head the only error is
    [Starts_before_covered]: read the segment before and ask again. *)
val plan
  :  at:float
  -> log_id:Keeper_turn_log.Log_id.t
  -> tail:Keeper_turn_log_store.tail
  -> now:Keeper_turn_log.mark
  -> covered:Keeper_turn_log_marks.covered
  -> event
  -> (Keeper_turn_log.line list, Keeper_turn_log_marks.range_error) result

(** What a path writes before it drops the head without reading it: a
    history clear that removes a head this build cannot decode, or a stop
    that deletes the session.

    [before] is the last mark and [after] is [after] of it: the trace the
    path leaves, no closed message, and the other stores the path changes.
    [closed_before] is empty because what goes cannot be read. [now]'s
    history is not looked at; with nothing written yet, the line is the
    log's first, at [after now].

    [ends_conversation]: the path is a history clear, so an [Announced
    Cleared] reset that names nothing follows in the same append. The first
    line says that what went is not known, and a reader cannot tell from it
    that the conversation ended.

    The line is written every time, even when the last mark already counts
    no closed message. A turn whose [Opened] was not written can grow the
    next head back past the last mark, and no count would show the drop
    then. *)
val drop
  :  at:float
  -> new_log_id:Keeper_turn_log.Log_id.t
  -> tail:Keeper_turn_log_store.tail
  -> now:Keeper_turn_log.mark
  -> after:(Keeper_turn_log.mark -> Keeper_turn_log.mark)
  -> ends_conversation:bool
  -> Keeper_turn_log.line list

(** Which of the head's messages the Keeper's Memory writer will still read
    from the head (§5.6). A unit reads a message a line names from the
    bundle the line points at, and the messages past the last unit's mark
    from the head. A rewrite of the head may change the first and must
    leave the others as they are. *)
type named =
  | No_log
  (** Nothing is written. The log a turn or a process start writes later
      starts at the head it finds, so no unit will read what the head holds
      now. *)
  | Named_below of int
  (** The messages below this count are not read from the head: a line
      names them, or the log started past them. It is the closed messages
      the last unit's mark counts, the tail's [point], or [0] when the head
      was replaced since: the next line is then a reset that puts the mark
      at the new head's empty start. *)

(** Whether a head on [trace] holding [closed_messages] closed messages was
    replaced since the line whose unit ends at [point]: it is on another
    trace, or holds fewer. The next line is then an [Unannounced] reset. A
    head replaced by one that already holds as many is not told apart. *)
val head_was_replaced : point:Keeper_turn_log.mark -> trace:string -> closed_messages:int -> bool

(** [trace] is the head's trace and [closed_messages] reads how many closed
    messages it holds. It is called only when the log has lines. Only the
    history decides, so the other stores of a mark are not read. *)
val named
  :  tail:Keeper_turn_log_store.tail
  -> trace:string
  -> closed_messages:(unit -> (int, 'error) result)
  -> (named, 'error) result

(** The first step of a Keeper's store start (§8.6): a log with no complete
    line gets its [Log_started], at the mark [now] gives. A log that has a
    line gets nothing and [now] is not called, so the stores are read for a
    first line only. An open turn is left open, which a process start does
    not do: a store start comes while the Keeper's turns run. *)
val start
  :  at:float
  -> new_log_id:Keeper_turn_log.Log_id.t
  -> tail:Keeper_turn_log_store.tail
  -> now:(unit -> (Keeper_turn_log.mark, 'error) result)
  -> (Keeper_turn_log.line list, 'error) result
