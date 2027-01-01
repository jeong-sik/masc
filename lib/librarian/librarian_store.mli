(** One Keeper's Memory on disk: the snapshot and the commit log that names
    it (RFC librarian-call-only-proposes §8.2 steps 2 to 5, §8.6).

    A synced commit line authorizes writing its snapshot. If the snapshot
    is one line behind, {!boot} writes it again from the confirmed tail.
    An append error requires a matching line at the previous end, synced
    together with the parent directory. An unconfirmed write may still
    be visible. Stop and recover before deciding whether to retry.

    Nothing here waits, takes the writer's lock or uses Eio. The writer holds
    [<keeper>.memory.lock] for as long as it lives and calls the commits
    where they cannot be cancelled. *)

module Current := Keeper_memory_os_current_types
module Digest := Agent_core.Checkpoint_objects

(** Why the store cannot be used. *)
type stop =
  | Log_diverged of
      { expected : Digest.digest (** The snapshot the log names. *)
      ; observed : Digest.digest (** The snapshot the file holds. *)
      }
  | Memory_unreadable (** The snapshot is absent, or is not one. *)
  | Log_unreadable
  (** The last line fails to decode or its revision contradicts the
      snapshot bytes it names. *)
  | Store_unwritable
  (** A read or a write failed, there is no turn log to name, or no
      valid next line can be written. An exhausted sequence or a rejected
      cursor transition leaves the existing journal untouched. *)
  | Raised of raised
  (** The writer's own code raised an exception it does not expect, while
      it booted or took an event (§9.2). No function here returns it.
      Booting again is the way out. *)

(** What was raised, as [Printexc.to_string] prints it, for an operator to
    read. Nothing matches on its words. *)
and raised = { detail : string }

(** The bytes at a snapshot path, as every reader of the file reads them
    first. No file is [Absent], something other than a regular file is
    [Not_a_snapshot_file], and a read that failed is [Not_read]. A
    dangling snapshot link does not authorize first-boot creation. *)
val read_snapshot_bytes : string -> (string, Librarian_snapshot_fault.t) result

(** The snapshot the bytes are, or [None] when they do not decode as one. *)
val decode_snapshot : string -> Current.t option

(** The stop a snapshot fault is wherever the store meets it: absent and not
    a snapshot are [Memory_unreadable], a read that failed is
    [Store_unwritable]. *)
val stop_of_snapshot_fault : Librarian_snapshot_fault.t -> stop

(** A store whose snapshot is the one its last line names. *)
type t

(** Memory: the snapshot the last line names. *)
val memory : t -> Current.t

(** The last line. What was read, and what the Keeper was doing, are in it. *)
val tail : t -> Librarian_log.line

(** Byte position just after the held journal row. *)
val log_end : t -> int

(** A receipt for the exact last complete row, with its end offset and
    raw byte digest. Comparing receipts assumes the same journal path. *)
type tip
val tip : t -> tip
val equal_tip : tip -> tip -> bool

(** Equality of canonical commit records, including cause and effects. *)
val same_line : Librarian_log.line -> Librarian_log.line -> bool

(** The most recent non-empty [Promote_to_world] batch and its notification
    sequence. On recovery these can be read from a checkpoint. Each promotion
    receipt continues to name its original commit across {!compact_log}. *)
val last_promotions : t -> (int * Librarian_lifecycle.world_promotion list) option

val last_rewrite : t -> Keeper_memory_commit_notifications.rewrite option
(** The last snapshot installed by this open store, even after a journal
    checkpoint. Holds only the two images and affected ordinary IDs.
    [None] on opening, adoption, recovery or an unverified transition.
    The writer must match both ends to its event before publication. *)

(** [memory_dir] holds the snapshot and the commit log, [turns_dir] the turn
    log.

    - No commit log, and a turn log: the first boot. A Keeper without a
      snapshot gets {!Librarian_envelope.empty}. A [Started] line names the
      snapshot and the place of the turn log's [Log_started]: its id, offset
      0 and its mark. A snapshot that is not one is [Memory_unreadable].
    - No commit log and no turn log, or a turn log whose first line is not a
      [Log_started]: [Store_unwritable]. [Started] has to name the turn log.
    - Before reusing an existing snapshot, confirm the file and its
      parent, then recheck the digest. A stopped process may have
      completed a rename without completing the parent sync.
    - The last line does not decode: [Log_unreadable].
    - The snapshot is absent or is not one: [Memory_unreadable].
    - The snapshot matches both the revision and the digest of the
      last line. Open it without rewriting either file.
    - The snapshot is the one the last line was committed on: it is written
      again from that line. Bytes that are not the ones the line names are
      not written: [Log_diverged].
    - If the digest matches the snapshot but the named revision
      contradicts those same bytes, the tail is [Log_unreadable].
    - Any other snapshot: [Log_diverged].
    - A read that fails for the snapshot, the commit log or the turn log, and
      a write that fails: [Store_unwritable]. A snapshot that was not read is
      not taken as absent.

    Only the first boot appends a line, so booting twice leaves what booting
    once does. *)
val boot
  :  memory_dir:string
  -> turns_dir:string
  -> keeper_id:string
  -> at:float
  -> (t, stop) result

(** Either a journal append is unconfirmed, or the line is durable but
    snapshot publication failed. Both cases stop the writer. The latter
    requires replay and must never be submitted as a new write. *)
type recovery = (stop, Librarian_log.commit) Librarian_registry_laws.recovery

type committed =
  | Committed of
      { store : t
      ; line : Librarian_log.commit
      }
  | Recovery_required of recovery
  | Stopped of stop (** No append was attempted. *)
  | Not_a_snapshot of Librarian_envelope.refusal
  (** The effects do not make a snapshot from Memory. No line was appended
      and the store is as it was. *)

(** Commits a direct write whose plan is [effects]
    ({!Librarian_direct.plan} of [t]'s Memory at the same [at]).

    + The snapshot file is read. Bytes other than the ones the last line
      names are [Stopped (Log_diverged _)], no file is
      [Stopped Memory_unreadable], and a read that fails is
      [Stopped Store_unwritable].
    + The line is made: it follows the last line's [seq], is committed on the
      last line's snapshot, and carries the last line's reading position and
      working state, which a direct write does not move.
    + The line is appended at the end that was read and synced.
    + The snapshot is written.

    The previous complete row's byte digest is checked under the
    append lock, including after a restart on a noncanonical row.
    On append failure a confirmed row at the expected offset with the
    same decoded contents completes the commit. Other observations return
    [Recovery_required (Append_unconfirmed stop)]. A failed snapshot
    replacement after sync gives [Recovery_required (Snapshot_pending line)]. *)
val commit_direct
  :  t
  -> at:float
  -> by:Librarian_effects.actor
  -> trace:string
  -> Librarian_direct.write
  -> Librarian_effects.t
  -> committed

(** Commits an answer whose plan is [plan] ({!Librarian_plan.of_answer} of
    [t]'s Memory at the same [at]), in the steps of {!commit_direct}. The
    line moves reading to [question.reach]: [covers_through] is [Through]
    its [line] and [within], and [covered] and [turn_log_offset] are its
    own. The turn log is the one the last line names. A [Replaced] working
    state is the line's as the answer wrote it, so [Replaced ""] leaves the
    empty text; [Kept] and [Not_valid_alone] carry the last line's.

    The cause is a [Read] of the question's id, trace and missing parts, by
    [slot]. Effects that add, see or remove a fact rewrite the snapshot with
    [librarian] as its source on [question.trace]. Effects that do none of
    these leave it: [after] is [basis] and the snapshot is not written. *)
val commit_read
  :  t
  -> at:float
  -> question:Librarian_read_result.question
  -> slot:string
  -> Librarian_plan.t
  -> committed

(** Commits an answer to the question that makes room (§7.4, §8.4), in the
    steps of {!commit_direct}. The line does not move reading: it carries the
    last line's reading position, so [covers_through] is where the item read
    alone ended. Its working state is the plan's as {!commit_read} takes it.
    The cause is a [Make_room] of the question's id and trace, by [slot].
    Effects that add, see or remove a fact rewrite the snapshot with
    [librarian] as its source on [question.trace]. The writer commits only a
    plan that {!changes}. *)
val commit_room
  :  t
  -> at:float
  -> question:Librarian_room_result.question
  -> slot:string
  -> Librarian_plan.t
  -> committed

(** Commits a [Molt_and_synthesize] pass asked by a
    {!Librarian_lifecycle.molt_trigger}: a committed compaction epoch or
    memory growth past [memory_os.facts_max_bytes]. Does not move turn-log
    reading position. *)
val commit_molt
  :  t
  -> at:float
  -> question:Librarian_room_result.question
  -> slot:string
  -> trigger:Librarian_lifecycle.molt_trigger
  -> Librarian_plan.t
  -> committed

(** Finite-storage log checkpoint compaction: flushes fact changes and historical removals from
    the live [.memory-log.jsonl] into the cold archive sidecar
    ([.memory-archive.jsonl]) and atomically rewrites the live log to a single
    [Checkpoint] baseline line preserving the exact current snapshot, revision,
    reading position, and working state. Malformed historical bytes and
    conflicting versions remain in the archive. It keeps the most recent 2,000
    detailed committed sequences, folds earlier changes to the last removal per
    absent fact, and records the folded sequence, revision and time range.
    Damaged and conflicting records remain visible as
    incomplete coverage after each checkpoint. Returns the updated store and the
    number of historical lines compacted. A replacement with an uncertain
    outcome is accepted only after confirming the intended baseline. *)
val compact_log : t -> at:float -> (t * int, stop) result

(** Re-check the current snapshot and confirmed raw journal tail. A
    failed compaction must not resume from its old handle without this. *)
val confirm : t -> (unit, stop) result

(** Whether committing [plan] without moving reading changes anything: its
    effects add, see or remove a fact, emit world promotions, or its working
    state is not the one the last line holds. [""] and no working state are
    the same: both hold none. An op that was not applied is no change: only
    an answer with an op that takes effect is committed (§7.4). *)
val changes : t -> Librarian_plan.t -> bool

(** A [Skip] line on disk. A skip has no effects, so it leaves Memory and
    the snapshot, and the line is the whole commit. *)
type skipped =
  { store : t
  ; line : Librarian_log.commit
  }

(** Passes [hole] with no answer, in steps 2 to 4 of §8.2: the line moves
    reading to [reach] as {!commit_read} does, has no effects, keeps the
    working state unless [reach] ends its conversation, and leaves the
    snapshot: [after] is [basis]. A file loss belongs to {!commit_restart}. A gap must name [reach.covered]
    and a rejected row its exact line. Both pass a whole row. An [Error]
    gives no acknowledgement. Recover before retrying. *)
val commit_skip
  :  t
  -> at:float
  -> hole:Librarian_log.hole
  -> Librarian_read_result.reach
  -> (skipped, stop) result

(** An operator's [Restart_reading] (§12.4): a [Skip] of [hole] whose line
    names [start]'s turn log and reads it from its first line, as a first
    boot does. It holds no working state and leaves the snapshot. Only a
    replacement from the previous file to [start], or the loss of the current
    offset in that file, can restart it.
    An [Error] gives no acknowledgement. Recover before retrying. *)
val commit_restart
  :  t
  -> at:float
  -> hole:Librarian_log.hole
  -> start:Keeper_turn_log_store.start
  -> (skipped, stop) result

type adoption_refusal =
  | Snapshot_mismatch (** The snapshot file does not hold the bytes named. *)
  | Snapshot_unreadable (** It holds them, and they are not a snapshot. *)
  | Not_adopted of stop
  (** A read or a write failed, or reading has to start over and there is no
      turn log to name. A failed confirmation may leave an adoption
      line. Reopen the writer before trying to adopt again. *)

(** An operator says the bytes the snapshot file holds are Memory
    (RFC §8.7): the way out of a store stopped as [Log_diverged] or
    [Log_unreadable]. [observed] names those bytes. The writer decides
    whether a stopped store may be adopted; this does not look at why it
    stopped.

    The line it appends is read from the log as it is now.

    - The last line decodes: a commit whose cause is the adoption, committed
      on the snapshot that line names. Reading goes on where that line says.
    - The last line does not decode, or there is none: a [Started] line that
      names [observed]. The place reading had reached was in the line that is
      lost, so the turn log is read from its first line again.

    Returns the store and the tip of the readable predecessor used by the
    confirmed append. [None] means reading started over. The snapshot file
    is not written. *)
val adopt
  :  memory_dir:string
  -> turns_dir:string
  -> keeper_id:string
  -> at:float
  -> by:string
  -> observed:Digest.digest
  -> (t * tip option, adoption_refusal) result

(** What a Keeper's Memory does once {!quarantine} has emptied it. *)
type after_quarantine =
  | Reads_on (** From where the journal's last line says. *)
  | Reads_again
  (** From the first line of its turn log: there is no journal, or its last
      line does not decode. A model reads all of it. *)
  | Stays_stopped
  (** The journal took no line. The empty snapshot is there to {!adopt} once
      the journal can take one. *)

(** What {!quarantine} would answer if the journal, as it stands now, takes
    its line. It only reads. *)
val after_quarantine
  :  memory_dir:string
  -> turns_dir:string
  -> keeper_id:string
  -> after_quarantine

(** An operator gives up a snapshot this build cannot read: a snapshot with no
    facts takes its place, and [by] adopts it in the journal as {!adopt} does.
    Boot calls this for an accepted quarantine, before any writer runs.
    [rejected_path] is a free name in the same directory; the file keeps its
    bytes under it. With no journal the first boot names the empty snapshot.

    [Ok] leaves a snapshot that decodes, whatever the journal took. [Error]
    says why the replacement could not be confirmed. Boot refuses then, and the
    next start examines the file again. *)
val quarantine
  :  memory_dir:string
  -> turns_dir:string
  -> keeper_id:string
  -> at:float
  -> by:string
  -> rejected_path:string
  -> (after_quarantine, string) result
