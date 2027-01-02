(** One Keeper's writer: the fiber that owns its Memory store
    (RFC librarian-call-only-proposes §8.2, §8.6, §9).

    The fiber takes [<keeper>.memory.lock], starts the store (the turn log's
    first line, then the boot: §8.6), and then takes one event at a time
    from its mailbox. What an event does is
    {!Librarian_machine}'s to say. A write waits for one commit and for
    nothing else: events that arrive during the boot wait in the mailbox and
    are handled in the order they came.

    An ask runs in a fiber of its own, on the writer's switch, and its
    result comes back through the mailbox. After every event the writer
    starts or cancels that fiber as {!Librarian_machine.fiber_change} says.
    A commit is not cancelled. A writer that ends cancels its ask. The ask
    reads the tail the writer shows while it waits for its next event, so
    it never reads a commit halfway.

    A reader does not go through the mailbox. {!status} is a value the
    writer replaces after every event.

    The writer says when the snapshot file holds a new revision, through
    {!Keeper_memory_commit_notifications}: after a commit that rewrote it,
    and when the store opens. The caller of a write has its answer first.

    Every function here can be called from any domain. {!run} is the
    exception: it is the fiber. *)

module Digest := Agent_core.Checkpoint_objects

type t

(** The writer's lock is [<keeper><lock_suffix>] in the Memory directory. The
    file is empty: only holding it means anything. *)
val lock_suffix : string

val lock_path_for_keepers_dir : keepers_dir:string -> keeper_id:string -> string

(** What a Keeper's request reads: how far the turn log is read, and what the
    Keeper was doing (§11.1). *)
type view =
  { turn_log : Keeper_turn_log.Log_id.t
  ; turn_log_offset : int
  ; covers_through : Librarian_log.position
  ; covered : Keeper_turn_log.mark
  ; working_state : string option
  }

(** The view a line of the commit log gives. A clear leaves the covered
    position in place and [working_state = None] for every request lane. *)
val view : Librarian_log.line -> view

type status =
  | Booting (** The lock or the store is being opened. *)
  | Open of Librarian_log.line (** The last line of the commit log. *)
  | Stopped of Librarian_store.stop
  | Retired (** The fiber has ended. This writer takes nothing more. *)

(** During prompt preparation the store may open before the first ask
    for its contents. *)
type initial_read = On_boot | On_demand

(** A writer that is [Booting] and does nothing until {!run}. What is sent
    to it before then waits in its mailbox.

    - [pending] carries only unissued work from a retired predecessor.
      It is latched before the initial lane declaration.
    - [now] stamps every line.
    - [registered] says whether the Keeper is in the Keeper registry: a
      {!retire} that finds it there is dropped.
    - [declared] is the declaration of now. The writer boots with none and
      reads it after any inherited wake. With [On_demand] the table calls
      {!request_reading} at the first real use. The writer then observes
      every {!declaration_changed} and each boot during {!resume}.
    - [ask] asks one question ({!Librarian_ask.run}) about the Keeper's
      stores [stores]. It and [ask_room] run in a fiber under the writer's
      switch. The writer also turns an ordinary exception escaping
      either callback into the matching [Raised] result. Cancellation
      and reserved exceptions ({!Llm_provider.Reserved_exn}) propagate.
    - [start_turn_log] is the store start's first step
      ({!Keeper_turn_log_store_start.run}), run before every boot: the first
      and the one a [Resume] does. [Error] stops the store as
      [Store_unwritable], with its text in the log. The writer only calls
      it: it writes no turn log line itself. *)
val create
  :  ?initial_read:initial_read
  -> ?pending:Pending_molt_lattice.t
  -> ?on_world_promotions:(keeper_id:string -> Librarian_lifecycle.world_promotion list -> unit)
  -> now:(unit -> float)
  -> registered:(unit -> bool)
  -> declared:(unit -> Librarian_machine.declared option)
  -> stores:Librarian_unit_content.stores
  -> ask:(Librarian_ask.input -> Librarian_read_result.t)
  -> ask_room:(Librarian_ask.room_input -> Librarian_room_result.t)
  -> start_turn_log:(unit -> (unit, string) result)
  -> Librarian_machine.place
  -> t

(** The writer's fiber: call it once, in a fiber of its own. It returns when
    the writer retires. An exception its own code raises while it boots or
    takes an event stops this writer as [Stopped (Raised _)], and the fiber
    goes on taking events (§9.2). Only cancellation and the reserved
    exceptions leave it, and they end the switch it runs in.

    The lock is taken without waiting. A writer that does not get it is
    [Stopped Store_unwritable], and {!resume} tries again. The lock is held
    until [run] returns. *)
val run : t -> unit

(** Marks a writer whose {!run} fiber was never started (e.g., owner switch
    shutting down) as retired and resolves its completion promise so callers
    blocked in {!write} / {!resume} / {!adopt} cannot hang. *)
val abort_unstarted : t -> unit

(** Enqueue the current declaration once if this writer was created with
    [On_demand]. The table does this before handing it to a caller. Never
    waits for boot, a mailbox reply, or an ask. *)
val request_reading : t -> unit

val status : t -> status

(** An observation never waits for a mailbox event. An open writer can certify
    a snapshot only between events. Every such interval has a fresh
    identity, including after an event with no durable changes. *)
type interval
type observation =
  (Librarian_store.stop, interval * Librarian_log.line) Librarian_observation_laws.observation

val observe : t -> observation
val same_interval : interval -> interval -> bool
val journal_end : interval -> int

(** Before a dependent read, let an open writer already processing an
    event reach a quiet interval or retire. This cancellable wait enqueues
    nothing. It certifies no data. Observe again around the actual read. *)
val await_publication : t -> unit

(** What the writer holds, for the operator's row (§12): the value of its
    state machine while it runs, which {!status} is read from. *)
type held =
  | Held_booting (** The lock or the store is being opened. *)
  | Held of Librarian_machine.t
  | Held_retired (** The fiber has ended. *)

val held : t -> held

(** Stable after [Retired]. Includes the machine's unissued work and all
    accepted offers that did not reach it before the owner ended. *)
val handoff : t -> Pending_molt_lattice.t

(** A [Closed] or a [Reset] line was appended to the Keeper's turn log. The
    hint carries nothing: the writer reads the turn log. *)
val turn_closed : t -> unit

(** The maintenance tick. *)
val pulse : t -> unit

(** The declaration may have changed. The writer reads it when it takes
    this. *)
val declaration_changed : t -> unit

(** Notify the writer that the Keeper's anchored compaction epoch advanced,
    scheduling proactive declarative molting and synthesis when open via the
    coalescing 1-slot molt mailbox. *)
val compaction_epoch_advanced : t -> epoch_id:int -> unit

(** Non-blocking structural molt notification (e.g., Memory OS growth past
    soft consolidation threshold). Joins atomically into a per-Keeper
    {!Pending_molt_lattice.Mailbox.mailbox} mailbox,
    so no request overwrites another, and enqueues at most one wake token into
    the writer's mailbox. The wake delivers everything joined since the last
    one as a single [Molts_requested]. If this event raises, the stopped
    owner retains the payload until a resume. This queue is in memory. *)
val request_molt : t -> trigger:Librarian_lifecycle.molt_trigger -> unit

(** Registry path. [false] means the owner has sealed its mailbox. Retry
    against the current table. [true] includes a notice in transit. *)
val offer_molt : t -> trigger:Librarian_lifecycle.molt_trigger -> bool

type 'answer asked =
  | Answered of 'answer
  (** An existing answer takes priority when the writer also ends.
      If an event was taken but interrupted before its answer, the
      caller receives an error. For a write [Recovery_required] carries
      its uncertain outcome. The registry must not resend it. *)
  | Ended
  (** The writer ended before it took the request. Nothing was done with
      it. Whether the Keeper has another writer is the registry's to say. *)

(** [Written] acknowledges a synced line and its snapshot. A synced line
    with an unsuccessful snapshot write is [Recovery_required].
    If the event raises before answering, the writer cannot determine
    whether the append began. It reports [Recovery_required] with
    [Append_unconfirmed] even if the exception preceded the append. *)
val write
  :  t
  -> by:Librarian_effects.actor
  -> trace:string
  -> Librarian_direct.write
  -> Librarian_machine.write_answer asked

val resume : t -> Librarian_machine.act_answer asked
val adopt : t -> by:string -> observed:Digest.digest -> Librarian_machine.act_answer asked

val restart_reading
  :  t
  -> observed:Keeper_turn_log.Log_id.t
  -> Librarian_machine.act_answer asked

val skip_item
  :  t
  -> by:string
  -> target:Librarian_machine.skip_target
  -> Librarian_machine.act_answer asked

val skip_line : t -> offset:int -> Librarian_machine.act_answer asked

type retirement =
  | Retired_now (** The lock is released and the fiber has ended. *)
  | Still_registered (** The Keeper is registered. The writer goes on. *)

(** Ends the writer of a Keeper that is no longer registered. Returns after
    the lock is released, so the Keeper's files can be removed. A writer
    that has ended already is [Retired_now]. *)
val retire : t -> retirement
