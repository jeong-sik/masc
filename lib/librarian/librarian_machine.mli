(** What one event does to one Keeper's writer
    (RFC librarian-call-only-proposes §9.2, §9.3): an ask, a turn that
    closed, the pulse, a new declaration, a direct write and an operator's
    act, in each state of an open or stopped store.

    Every function is synchronous and returns the next value with the
    answer. None waits for a model. The commits and the reads that start the
    next ask happen inside them, and the store and the turn log do the I/O.
    The fiber that owns a Keeper's writer boots first and then calls one of
    these for each event it takes from its mailbox, where it cannot be
    cancelled; events that arrive during the boot wait there. Only the ask
    runs in a fiber of its own: {!fiber_change} says how to keep that fiber
    in step with the value.

    [Booting] and [Retired] are {!Librarian_writer.status}'s. An ask reads at
    the width the writer's narrowing gives, within
    [memory_os.read_max_turns] ({!Librarian_width}, §7.6). At one item the
    bottom decides ({!Librarian_bottom}, §7.4): the item alone, a skip, or
    [Refused_at_bottom]. An item read alone is followed by the question that
    makes room.

    {b The proofs.} [proofs/writer_progress/README.md] (RFC §21.3) maps the
    retired [LibrarianWriter] model's 31 configurations to the verified Rocq
    suites and [proofs/writer_progress/Composition.v]. The historical model
    names are these:

    {v
    model                             here
    "Idle" "Asking" "Resting"         Idle, Asking, Resting
    "Stopped", Stop(m, why)           Stopped
    "RaB"                             Refused_at_bottom
    "Booting" "Retired" "Absent"      Librarian_writer.status, Librarian_writers
    HandleHint                        decide _ Turn_closed
    PulseIdle, PulseResting           decide _ Pulse
    HandleAsk                         decide _ (Ask_ended _)
    Declaration                       decide _ (Declaration_changed _)
    Write, HandleWrite                write
    Resume                            resume
    Adopt                             adopt
    RestartReading                    restart_reading
    SkipLine                          skip_line
    BootFinish                        booted
    FreshMem(m.lane)                  booted from the lane and the last number only
    Start(m, c, fb)                   the next ask, inside these functions
    Committing                        a store commit and the rule of a failed one
    m.lane, Q(l)                      t.lane, the lane value's question side
    m.askNo, m.askLane, m.rs          asking.ask, asking.lane, asking.removed_rev
    m.seen, FileLen                   Idle's seen_turns, the turn log's version
    held                              Librarian_memory_lane.lane_held
    c.gid                             Session.issued in WriterQuestionLaws.v
    msg.no, msg.res                   Ask_ended's ask and result
    v}

    {!Librarian_width} applies the narrowing rules extracted from
    [proofs/librarian_width/LibrarianWidthLaws.v].

    The model's results map to {!Librarian_read_result.t}: ["answer"] is
    [Answered], ["nothing"] [Nothing_to_ask], ["missing"] [Nothing_readable],
    ["span"] [Span_unknown], ["diverged"] [Memory_diverged] and
    [Snapshot_fault] (the model's [snapBad] is a snapshot that does not
    decode, and it stops the store either way), ["fault"]
    [Input_fault], ["failed"] [Ask_failed], and the lane results
    ([LaneRes]) are [No_answer]. Its ask kinds ["range"], ["alone"] and
    ["room"] are [Read (Read_range _)], [Read Read_item_alone] and [Room _].
    Its room results map to {!Librarian_room_result.t}: ["room_answer"] is
    [Room_answered], and ["room_fits_none"] and ["room_other"] are the rest:
    [Room_not_answered] with an input refusal from every slot declared
    when issued is ["room_fits_none"]. The model's [room] values ["stale"],
    ["unchanged"] and ["made"] are the three ways a [Room_answered] ends
    here. The model's [last], [lastOne], [lastSil], [lastBasis], [lastLane],
    [room], [roomMem], [roomLane] and [alone] are [t.last_read],
    [t.last_room] and [t.read_alone] ({!Librarian_last}). *)

module Digest := Agent_core.Checkpoint_objects

(** Where one Keeper's files are: the snapshot and the commit log in
    [memory_dir], the turn log in [turns_dir]. *)
type place =
  { memory_dir : string
  ; turns_dir : string
  ; keeper_id : string
  }

(** The lane value declared now, and the registry's resolution of it that a
    walk and {!Librarian_memory_lane.lane_held} read. *)
type declared =
  { value : Librarian_memory_lane.t
  ; resolved : Runtime_exact_output_registry.resolved_lane
  }

(** What an ask asks for. *)
type asked =
  | Read of Librarian_read_result.asked
  (** [Read_range]: the width it reads at, {!Librarian_width.next} of the
      narrowing when it started, within [memory_os.read_max_turns]; a refusal
      goes onto the level this names.
      [Read_item_alone]: the head item alone, asked only on the bottom's
      verdict. *)
  | Room of Librarian_room_result.asked
  (** Memory and the working state, with no unit: asked right after an item
      read alone was committed (§7.4) with [molt_trigger = None], or on a
      {!Librarian_lifecycle.molt_trigger} with [molt_trigger = Some _] to
      commit via {!Librarian_store.commit_molt}
      followed by {!Librarian_store.compact_log}. *)

(** One allocation shared by an outstanding ask and its callback.
    The positive number shown in health responses can wrap. Only the
    ticket identifies an ask, including across a stop or resume.
    A new full molt ticket carries the complete batch until dispatch.
    The public [issue] constructor makes a ticket with no such work. *)
module Ticket : sig
  type t
  val issue : after:int -> t
  val number : t -> int
end

(** A hint for an idle pulse, never authority to consume a turn. *)
type turn_version

(** The ask that is out. *)
type asking =
  { ask : Ticket.t
  ; since : float (** When it started. *)
  ; lane : declared
  (** The declaration it started with: the lane value its question carries
      and the resolution its walk goes through. *)
  ; removed_rev : (string * int) list
  (** Every fact a direct write removed while it was out, with the [seq] of
      the commit that removed it, newest first. The read plan
      receives the chronological list. *)
  ; asked : asked
  ; checking_empty : turn_version Librarian_progress_laws.Advance.attempt
  (** [Checking version] remembers the observation that led to the
      retry, including a change detected after the scan. Yield on a
      second empty reply if work remains but no new version is visible. *)
  ; bottom : Librarian_bottom.t
  (** The head item's size facts when it started. The ask calls no slot
      that has one under its question's id. *)
  }

type state =
  | Idle of
      { store : Librarian_store.t
      ; seen_turns : turn_version option
      (** The turn log's version when the last next ask found nothing to
          ask. [None]: it could not be read, and the next pulse reads the
          turn log. *)
      }
  (** Nothing is unread, or there is no lane value. *)
  | Asking of
      { store : Librarian_store.t
      ; asking : asking
      }
  | Resting of Librarian_store.t
  (** Something is unread and the last ask ended without a commit. The next
      pulse asks again unless every slot is held. *)
  | Refused_at_bottom of Librarian_store.t
  (** Every slot the lane declares gave a size fact to the head item's
      question and not every one was for the input (§7.4). No slot is left
      to ask and none says the item fits below, so nothing is asked or read
      until an event can change the question: a direct write, another lane
      value, or the operator. *)
  | Stopped of Librarian_store.stop

(** What the writer holds in memory beside the state (§9.1). Nothing of it
    is on disk. *)
type t =
  { state : state
  ; lane : declared option (** [None]: no lane value is declared. *)
  ; last_ask : int (** Last display number, initially zero. *)
  ; narrowing : Librarian_width.t
  (** The ranges the lane refused. A boot starts with none; another lane
      value and an adoption empty it. A pulse, a direct write and a
      [Resume] of a rest leave it as it is. *)
  ; bottom : Librarian_bottom.t
  (** The head item's size facts. A boot starts with none; a commit that
      moves reading and a [Resume] empty it. Another lane value and an
      adoption at the held tip preserve it. A fact is held under one question's id and one
      slot's key, so a fact about a question or slot not asked now is not
      found, and the item alone is the same question under every Memory. *)
  ; stopped_at : Librarian_store.tip option
  (** Tip held before stopping an open store. A failed boot holds none.
      Adoption can reuse the read history only on that exact predecessor. *)
  ; last_read : Librarian_last.read option
  (** How the last reading ask that set it ended (§12.2). [None]: none has
      since the boot or cursor reset. A [Resume] of a rest preserves it.
      An accepted [Restart_reading], [Skip_item] or [Skip_line] empties it (§9.2). *)
  ; last_room : Librarian_last.room option
  (** How the last room ask ended. A committed range read empties it: what
      it said is about the Memory before that read. *)
  ; read_alone : bool
  (** The last committed read was of an item alone, without Memory (W3). *)
  ; pending_molt : Pending_molt_lattice.t
  (** Molt requests latched while an ask was in flight (or while no lane was
      declared, or while the store was stopped), joined so that no reason
      overwrites another. Ordinary commit growth includes the source
      snapshot and pending invalidations, sampled once for both sides.
      A source read error still allows an ordinary-only crossing and
      cannot cancel a held request. One molt ask labelled by
      {!Pending_molt_lattice.primary} discharges them all as soon as the
      active ask settles, without ever spinning from [ended_molt] itself. *)
  ; pending_molt_categories :
      (Librarian_lifecycle.molt_trigger option * Keeper_memory_os_types.category list) option
  (** Remaining per-category chunks to molt/consolidate after a full-memory
      room/molt ask hit [Fits_none] across all declared slots. *)
  }

(** [Pending_molt_lattice.latch]: the join of the held requests with one
    more. The unconditional [Compaction_epoch_advanced _] is never
    overwritten by a conditional [Memory_growth_molt_requested _]. Shared by
    the machine state latch and the writer's coalescing molt mailbox. *)
val latch_pending_molt
  :  Pending_molt_lattice.t
  -> Librarian_lifecycle.molt_trigger
  -> Pending_molt_lattice.t

(** A token for one slot's outcome, as the Keeper's log and the operator's
    row name it. *)
val unanswered_token : Librarian_slot_outcome.unanswered -> string

(** Whether anyone may read the post. [false] too when the Board has not
    started or does not hold the post. *)
val is_public_board_post : Board_types.Post_id.t -> bool

(** The store's boot (§8.6): open, or the reason it stopped. *)
val boot : place -> at:float -> (Librarian_store.t, Librarian_store.stop) result

(** The value of a writer whose boot ended in [opened]: [Stopped], or the
    next ask on the store it opened. A writer is made with this, and a
    resumed one is made again with it: nothing of the value before the boot
    is kept but [lane], the declaration the writer holds, and [last_ask]. The
    narrowing starts empty.

    [last_ask] continues the display sequence after a resume. It rolls
    over to one after [Int.max_int]. Late callbacks retain their original
    ticket even when another ask displays the same number. *)
val booted
  :  place
  -> at:float
  -> lane:declared option
  -> last_ask:int
  -> (Librarian_store.t, Librarian_store.stop) result
  -> t

(** A value whose store is not open: [Stopped stop], with no width or size
    fact held and nothing from its last asks: [last_read], [last_room] and
    [read_alone] are empty, as after a boot. It reads and writes nothing, and
    [Resume] boots it again. A boot that fails ends here, and so does a
    writer whose own code raised while it booted or took an event (§9.2): it
    keeps its [lane] and its [last_ask]. A store that stops on a fault of its
    own keeps all of the value it had and changes the state alone. *)
val stopped : lane:declared option -> last_ask:int -> Librarian_store.stop -> t

(** Stop after an event raised. Retain the current lane and ask counter
    and any unissued structural work. A failed observer after the
    fiber change must not reissue an already dispatched molt. *)
val interrupted
  :  Pending_molt_lattice.dispatch
  -> before:t
  -> taken:Pending_molt_lattice.t
  -> published:t
  -> Librarian_store.stop
  -> t

(** How an ask ended, with what it was asked for. *)
type ended =
  | Read_ended of
      { asked : Librarian_read_result.asked
      ; result : Librarian_read_result.t
      }
  | Room_ended of Librarian_room_result.t

type event =
  | Turn_closed (** A [Closed] or a [Reset] line was appended to the turn log. *)
  | Pulse
  | Ask_ended of
      { ask : Ticket.t
      ; result : ended
      }
  | Declaration_changed of declared option
  | Molts_requested of Pending_molt_lattice.t
      (** Every molt request the writer's mailbox coalesced since its last
          wake: a committed compaction epoch, or a commit that grew the
          rendered current facts past [memory_os.facts_max_bytes]. Delivered
          as one event so one molt ask discharges them all. *)

(** One event (§9.3). A [Declaration_changed] whose lane value is the one
    held does not reach the table: the registry and the runtime table send
    it on every publication. Its resolution replaces the held one and
    nothing else changes, so the next ask and a rest's held check go through
    the target the registry published last (a new credential or body
    timeout comes with the same value). One with another value empties the
    narrowing, in every state.

    {b The next ask} (§9.2). The turn log's version is read first. With no
    lane value the writer is [Idle] with that version. Otherwise the turn log
    is read from the tail ({!Librarian_unread.read} up to the first unit
    with items): something unread is [Asking] with a fresh ticket following
    [last_ask], at the width {!Librarian_width.next} gives within
    [memory_os.read_max_turns], with the size facts held; nothing is [Idle] with the version read first, so a turn
    appended during the read is not counted as seen. The head item alone is
    asked the same way, only on the bottom's verdict below.

    {b A late answer.} An [Ask_ended] whose ticket differs from the current ask's
    is dropped in every state. One that carried an answer is counted
    ([LibrarianLateAnswers], by keeper).

    {b A failed commit} (§9.2). A line on disk whose snapshot was not
    written stops the store as [Store_unwritable]. No line stops it for the
    reason the store gives. Effects that make no snapshot leave the store
    as it was and the writer [Resting]: asking again at once would ask the
    same question.

    {v
    state     event                              next
    Idle      Turn_closed                        the next ask
    Idle      Pulse                              Idle with the same file version;
                                                 else the next ask
    Idle      Declaration_changed                held; the next ask
    Asking    Turn_closed, Pulse                 Asking
    Asking    Ask_ended, the current ask         the table below
    Asking    Declaration_changed, another       held; the next ask: the ask is cancelled
              question side or no lane value
    Asking    Declaration_changed, slots only    held; Asking: the answer is still committed
    Resting   Turn_closed                        Resting
    Resting   Pulse                              Resting when every slot is held; else the next ask
    Resting   Declaration_changed                held; the next ask
    Refused_at_bottom  Turn_closed, Pulse        Refused_at_bottom
    Refused_at_bottom  Declaration_changed       held; the next ask
    Stopped   Turn_closed, Pulse                 Stopped
    Stopped   Declaration_changed                held; Stopped
    any       Ask_ended, not the current ask     as it was: a late answer
    v}

    A current callback must be of the issued kind. Reading callbacks
    echo the issued width. A proposed answer echoes the question ID and
    comes from a slot of the issued lane, even if only the slot list has
    since changed. A room or molt question carries the requested trace.
    A mismatch fails the outstanding ask before planning or writing.

    The current reading ask's result:

    {v
    Answered          planned ({!Librarian_plan.of_answer} with the removals in commit order),
                      committed ({!Librarian_store.commit_read}); the narrowing counts
                      what it passed. A range: the next ask. The item alone: the
                      question that makes room at once, when no fact was removed and
                      the lane value is the one the item was asked with; otherwise
                      the next ask
    Nothing_to_ask    the next ask. When a retry also reports nothing
                      and work remains without evidence of a new version,
                      rest with [Ask_failed Read_failed] until a pulse.
    No_answer         Mismatched requests, unreadable offers and ranges
                      beyond the issued limit are read failures. Only outcomes from the
                      original walk count. Judge them over the lane declared now.
                      More than one item: one of them refused, narrowed by what the
                      question carried; the next ask. None refused: rest.
                      One item, or the item alone: its sized refusals are learnt
                      ({!Librarian_bottom.learn}). A question made against another
                      snapshot than the tail's now: the next ask. Otherwise
                      {!Librarian_bottom.decide} over the lane now:
                        Input, with Memory     the item alone is asked at once
                        Input, alone           Skip (Item_exceeds_window missing)
                                               committed at reach; the narrowing counts
                                               what it passed; the next ask
                        All_not_input          Refused_at_bottom
                        Not_all                rest
                      Rest: Resting, or the next ask when none of them is in the
                      result and the lane value is not the one the ask started with
    Nothing_readable  A whole range with zero visible items in the head.
                      Skip (Content_missing missing) committed at reach; the narrowing
                      counts what it passed; the next ask
    Span_unknown      Skip (Unknown_span {before; after = reach.covered}) committed
                      at reach; the next ask
    Memory_diverged   Stopped (Log_diverged _)
    Snapshot_fault    Stopped ({!Librarian_store.stop_of_snapshot_fault}): absent and
                      not a snapshot are Memory_unreadable, a failed read
                      Store_unwritable
    Input_fault       Resting
    Ask_failed        Resting
    v}

    The current room ask's result (§7.4: making room never holds reading
    up, and the narrowing and the size facts stay as they are):

    {v
    Room_answered          a fact removed while it was asked: not committed; the
                           next ask. Otherwise planned against Memory now: a plan
                           that {!Librarian_store.changes} is committed
                           ({!Librarian_store.commit_room}), one that does not is
                           not; the next ask
    Room_not_answered      judge E5 over the original slots. A full question
                           about the current snapshot refused for input size
                           by all slots held now can split into categories.
                           Otherwise the next ask
    Room_failed            the next ask
    Room_memory_diverged   Stopped (Log_diverged _)
    Room_snapshot_fault    Stopped, as Snapshot_fault
    v}

    An answer that is not committed, and an ask no slot answered, leave
    their outcome in the Keeper's log only. *)
val decide : place -> t -> at:float -> event -> t

(** Why a Keeper's Memory takes neither a write nor an act. *)
type unavailable =
  | Store_stopped of Librarian_store.stop
  | Writers_closed
  (** The workspace's writer switch ended. Keeper registration is unknown. *)
  | Keeper_retired
  (** The Keeper is not registered, so it has no writer. No state here
      answers this: a writer that retires ends, and whoever looks for the
      Keeper's writer finds none. *)

type write_answer =
  | Written of Librarian_log.commit (** Journal and snapshot acknowledged. *)
  | Recovery_required of Librarian_store.recovery
  (** This request reached the writer. Recovery distinguishes an unknown
      append from a known commit awaiting snapshot publication. *)
  | Already_held
  | Already_done
  | Already_absent
  | Refused of Librarian_direct.refusal
  | Not_a_snapshot of Librarian_envelope.refusal
  (** The plan's effects do not make a snapshot. Nothing was written. *)
  | Unavailable of unavailable

(** A direct write (§8.5), committed at once in every state of an open
    store: it does not wait for an ask.

    - The write is planned against Memory and, when the plan writes,
      committed. The state stays what it was. An answer that writes no line
      leaves the value as it was.
    - [Asking]: the facts the commit removed join [removed_rev] with its
      [seq], so the answer cannot bring back what was removed while it was
      asked.
    - [Refused_at_bottom]: a commit is followed by the next ask. Memory
      changed, so the head item with Memory is another question (§9.3).
    - If a check returns [Stopped] before the append, the machine stops
      and answers [Unavailable (Store_stopped _)]. Once an append is
      attempted, a failure to confirm the line or publish its snapshot
      answers [Recovery_required]. A later boot checks the tail and
      recovers the snapshot when possible.
    - [Stopped s]: [Unavailable (Store_stopped s)]. *)
val write
  :  place
  -> t
  -> at:float
  -> by:Librarian_effects.actor
  -> trace:string
  -> Librarian_direct.write
  -> t * write_answer

(** What an operator's [Skip_item] names (§12.4). Each carries the turn log
    reading stands in, so a name read from another file is never taken. *)
type skip_target =
  | Head_item of
      { turn_log : Keeper_turn_log.Log_id.t
      ; line : int (** Byte offset of the head unit's line. *)
      ; item : Librarian_unit.item_name
      }
  (** The first unread item. *)
  | Unreadable_unit of
      { turn_log : Keeper_turn_log.Log_id.t
      ; line : int
      }
  (** The head unit, when a bundle it names is there and does not read now
      ({!Librarian_unit.Content_unreadable}): no item of it can be named. *)
[@@deriving eq]

type act_refusal =
  | Nothing_to_resume
  | Not_stopped
  | Snapshot_mismatch
  | Snapshot_unreadable
  | Not_replaced
  (** The turn log is not the one named, or it is the one reading names and
      the stored position is still usable. *)
  | Turn_log_unread
  (** The turn log could not be read now, so the act's condition was not
      read. Nothing changed. *)
  | Not_the_head of { now : skip_target option }
  (** The target is not what a [Skip_item] would name now. [now] is that
      name, to send again. [None]: reading has no head item to skip.
      Nothing is unread, the writer passes the head itself, or reading
      stops on a line or a turn log another act passes. *)
  | Not_the_faulted_line
  (** The offset is not the line a [Skip_line] would pass now. Nothing is
      unread, a unit that holds an item or an unannounced reset comes
      first, reading stops on another line, or the file is another turn
      log or the stored offset is lost, which [Restart_reading] passes. *)
  | Turn_log_stopped_on_line
  (** The offset is the line reading stops on, and the turn log stops on it
      too: the read of the file's tail that every append of the turn log
      starts with fails on this line, so the file grows no more
      ({!Keeper_turn_log_store.read_error}). A skip would leave nothing
      unread while no later turn reaches Memory, so the line is not passed
      and how the last ask ended is kept. The way out is the file's: it is
      deleted with the server stopped, and reading is restarted in the new
      file (RFC §18.5). *)
  | Content_unread
  (** A byte file or the external store could not be read now, so the
      act's condition was not read. Nothing changed. *)
  | Act_unavailable of unavailable

type act_answer =
  | Done
  | Not_done of act_refusal

(** An operator's [Resume] (§9.3, §12.4).

    - [Stopped]: [boot] once more, and {!booted} makes the value again from
      what it returns. The writer passes the boot it ran when it started,
      which takes its lock before it opens the store. [Done] says the boot
      ran. The state says how it ended. The owner supplies [declared] to
      refresh the lane after boot, including a failed boot. A declaration
      event may itself have raised before its value was installed.
    - [Resting], [Refused_at_bottom]: the head item's size facts are emptied
      and the next ask follows, which calls every slot again.
    - [Idle], [Asking]: [Not_done Nothing_to_resume], and [boot] is not
      called. *)
val resume
  :  ?declared:(unit -> declared option)
  -> place
  -> boot:(unit -> (Librarian_store.t, Librarian_store.stop) result)
  -> t
  -> at:float
  -> t * act_answer

(** An operator adopts the snapshot file of a store stopped as
    [Log_diverged] or [Log_unreadable] (§8.7); the narrowing is emptied and
    the next ask follows. Only a commit on the exact held tip retains
    size facts, read and room verdicts and the last read's alone flag.
    Otherwise the writer starts a fresh observation with the held lane,
    last ask number and pending molt. A store stopped for another reason is [Act_unavailable (Store_stopped _)]:
    booting again is its way out. A store that is not stopped is
    [Not_stopped]. A snapshot mismatch or a decoding refusal leaves the
    value as it was. A store error records the new stop, so an uncertain
    append requires [resume] before a further adoption. *)
val adopt
  :  place
  -> t
  -> at:float
  -> by:string
  -> observed:Digest.digest
  -> t * act_answer

(** An operator restarts reading on the turn log the file is now (§12.4).
    The condition is read from the disk when the act is taken, not from the
    state or the last ask's result. The file's first line names [observed],
    and the reader, run again from the tail, finds either:

    - another turn log than the tail names: a [Skip (Turn_log_replaced _)];
    - the same one with an invalid offset, a vanished partial unit
      or a changed partition: a [Skip (Position_lost _)].

    A position fault must still be present when checked again in
    the file of the same length. A changed length calls for a retry.

    The line names the file and reads it from its first line, as a first
    boot does. It leaves the snapshot. It holds no working state: the file
    may have lost a history clear that reading had not met, and the answers
    write that state again as they read. The narrowing and the size facts are
    emptied, an ask that is out is cancelled, and the next ask follows.

    In [Idle], [Asking], [Resting] and [Refused_at_bottom]. Any other answer
    of the reader is [Not_done Not_replaced]; a file that cannot be read now
    is [Not_done Turn_log_unread]. A refusal leaves the value as it was, an
    ask that is out included. [Stopped s] is
    [Not_done (Act_unavailable (Store_stopped s))]. An unconfirmed commit
    stops the store with [s] and is
    [Not_done (Act_unavailable (Store_stopped s))] (§9.2). *)
val restart_reading
  :  place
  -> t
  -> at:float
  -> observed:Keeper_turn_log.Log_id.t
  -> t * act_answer

(** An operator skips the head of reading (§12.4). The condition is read
    from the disk when the act is taken: the turn log and the unit content
    are read from the tail the way a question of the head item alone reads
    them, in [stores].

    - [Head_item]: it is the first unread item now. The [Skip
      (Operator_skipped { by; missing })] line passes it and names the
      parts that question would name as missing.
    - [Unreadable_unit]: the head unit's content does not read now. The
      line passes the rest of that unit.

    The working state and the snapshot are kept. The size facts are
    emptied, the width memory counts the line as a commit of what it passed
    (§7.6), an ask that is out is cancelled, and the next ask follows.

    In [Idle], [Asking], [Resting] and [Refused_at_bottom]. A target that is
    not what the read finds is [Not_done (Not_the_head { now })]. A turn log
    that cannot be read now is [Not_done Turn_log_unread], and other files
    are [Not_done Content_unread]. A refusal leaves the value as it was, an
    ask that is out included. [Stopped s] is
    [Not_done (Act_unavailable (Store_stopped s))], and so is a commit that
    cannot be confirmed, which stops the store with [s] (§9.2). *)
val skip_item
  :  place
  -> stores:Librarian_unit_content.stores
  -> t
  -> at:float
  -> by:string
  -> target:skip_target
  -> t * act_answer

(** An operator passes a line of the turn log that reading stops on
    (§12.4). The condition is read from the disk when the act is taken: the
    reader, run again from the tail, stops at the line at [offset] because
    the line does not decode or is out of order, and no unit before it
    holds an item ({!Librarian_unread.stop}).

    The [Skip (Line_unreadable { offset; sha })] line passes that line and
    the item-less units before it. Reading goes on just past the line, and
    stays covered to where the units before it ended: the line moves no
    mark. [sha] is of the line's bytes without its line break. After
    checking the writer's tail the act checks the log id, the tail's
    required extent, both row boundaries and [sha] once more. An append
    keeps the row valid. A failed check leaves the cursor in place.

    The working state and the snapshot are kept, and so is the width
    memory: no unit with items was passed. The size facts and how the last
    ask ended are emptied, an ask that is out is cancelled, and the next
    ask follows.

    In [Idle], [Asking], [Resting] and [Refused_at_bottom]. Any other answer
    of the reader is [Not_done Not_the_faulted_line]; a file that cannot be
    read now is [Not_done Turn_log_unread]. A refusal leaves the value as it
    was, an ask that is out included. [Stopped s] is
    [Not_done (Act_unavailable (Store_stopped s))], and so is a commit that
    cannot be confirmed, which stops the store with [s] (§9.2).

    A line the turn log itself stops on is not passed. Every append of the
    turn log starts with {!Keeper_turn_log_store.read_tail}; when that read
    fails on the line at [offset] as [Row_undecodable], the answer is
    [Not_done Turn_log_stopped_on_line]. The read does not reach a line when
    the lines after it say where the next unit starts and whether a turn is
    open, and that line is passed. A tail that cannot be read now is
    [Not_done Turn_log_unread]. *)
val skip_line : place -> t -> at:float -> offset:int -> t * act_answer

(** What the writer's fiber does to the ask's fiber after one step. *)
type fiber_change =
  | Keep (** The same ask is out, or none is and none starts. *)
  | Start of asking
  | Cancel (** The ask that was out is not the current one any more. *)
  | Cancel_then_start of asking

(** Compare the tickets before and after the step. The same
    ticket is [Keep], another is [Cancel_then_start], an ask only before is
    [Cancel], only after is [Start]. Cancelling an ask that has ended does
    nothing. Whether to ask is decided only by the state. *)
val fiber_change : before:t -> after:t -> fiber_change
