(** The writers of this process: one for every registered Keeper
    (RFC librarian-call-only-proposes §8.6, §9.5, §11.1).

    Nothing starts or stops a writer by name. The table follows the Keeper
    registry: whoever asks for a registered Keeper's writer gets the live
    one, and a new one is made when there is none or the last one ended. A
    Keeper that is not registered gets none. So the code that brings a
    Keeper up and the code that takes it out of the registry do not call
    this module to start or stop anything.

    The table reserves one writer by compare-and-set, then confirms the
    registration before handing it to the boot fiber. A concurrent removal
    either finds that reservation or prevents it from opening any files.

    Every function but {!create} can be called from any domain. *)

module Digest := Agent_core.Checkpoint_objects

type t

(** Writers run on [sw], in the domain that calls [create], and so do their
    asks.

    [registered] says whether a Keeper has a writer: it is in the Keeper
    registry and writes a turn log. [place] is where that Keeper's files
    are, and [stores] where its turns' content is. [now] stamps every line.
    [ask] asks one question ({!Librarian_ask.run}). [start_turn_log] is a
    Keeper's store start first step, which its writer runs before every
    boot ({!Librarian_writer.create}). A table starts with no declaration,
    so no writer asks before {!declaration_changed}. *)
val create
  :  sw:Eio.Switch.t
  -> now:(unit -> float)
  -> registered:(string -> bool)
  -> place:(string -> Librarian_machine.place)
  -> stores:(string -> Librarian_unit_content.stores)
  -> ask:(Librarian_ask.input -> Librarian_read_result.t)
  -> ask_room:(Librarian_ask.room_input -> Librarian_room_result.t)
  -> start_turn_log:(string -> (unit, string) result)
  -> t

(** Install or clear the callback invoked whenever a Keeper's Librarian commits
    verified [Promote_to_world] proposals. *)
val set_world_promotions_callback
  :  t
  -> (keeper_id:string -> Librarian_lifecycle.world_promotion list -> unit) option
  -> unit

(** Let a registered Keeper open its store without asking a lane to
    read it. Does not wait, resume a stopped writer, send a close hint or
    snapshot a view. Normal access still requests the current declaration
    and reads the live writer. *)
val prepare_view : t -> string -> unit

(** What a Keeper's request reads (§11.1). It does not wait for the writer.

    - [`Booting]: the writer is opening its store. A registered Keeper that
      has no writer yet gets one here. An earlier {!prepare_view} may
      already have opened the store.
    - [`Stopped _]: the store is stopped.
    - [`No_writer]: the Keeper is unregistered or this table has closed. *)
val view
  :  t
  -> string
  -> (Librarian_writer.view, [ `Booting | `Stopped of Librarian_store.stop | `No_writer ]) result

(** A direct write to a Keeper's Memory. Waits for the writer's answer: its
    boot when it is booting, and one commit.

    [Unavailable Keeper_retired] is the answer for a Keeper that is not
    registered. [Unavailable Writers_closed] reports a closed table,
    including when it closed before a queued write ran. A writer that
    ended before it took the write did nothing with it, so the write
    goes to the Keeper's next writer. *)
val write
  :  t
  -> string
  -> by:Librarian_effects.actor
  -> trace:string
  -> Librarian_direct.write
  -> Librarian_machine.write_answer

val resume : t -> string -> Librarian_machine.act_answer

val adopt
  :  t
  -> string
  -> by:string
  -> observed:Digest.digest
  -> Librarian_machine.act_answer

val restart_reading
  :  t
  -> string
  -> observed:Keeper_turn_log.Log_id.t
  -> Librarian_machine.act_answer

val skip_item
  :  t
  -> string
  -> by:string
  -> target:Librarian_machine.skip_target
  -> Librarian_machine.act_answer

val skip_line : t -> string -> offset:int -> Librarian_machine.act_answer

(** Call after unregistering and before removing the Keeper's files.
    [Retired_now] requires both an absent registration and no writer
    holding the files. [Still_registered] blocks removal even when the
    Keeper has yet to request its first writer. The caller holds the
    lifecycle fence against a new registration during removal. *)
val retire : t -> string -> Librarian_writer.retirement

(** A [Closed] or a [Reset] line was appended to the Keeper's turn log
    (§9.5). A registered Keeper gets its writer, and the writer the hint. *)
val turn_closed : t -> string -> unit

(** The declaration of now, for every writer of the table and every writer
    made after it. [None]: no lane value is declared. *)
val declaration_changed : t -> Librarian_machine.declared option -> unit

(** The maintenance tick. Every Keeper of [keepers] that is registered gets
    its writer and a pulse, and the writer of every Keeper that is no longer
    registered is retired asynchronously. A pulse from another domain
    queues both starts and retirements for the switch's own domain.
    At most one retirement per Keeper is queued or waiting at a time.
    A failed lookup is logged for that Keeper and retried on another
    pulse. Cancellation and reserved exceptions propagate. *)
val pulse : t -> string list -> unit

(** Notify a Keeper's writer that its anchored compaction epoch advanced. *)
val compaction_epoch_advanced : t -> string -> epoch_id:int -> unit

(** Non-blocking structural molt notification (e.g. Memory OS growth past soft
    consolidation threshold) routed to the Keeper's Librarian writer via its
    coalescing 1-slot molt mailbox. Returns [false] on a closed table
    or a missing registration. Accepted unissued work follows the next
    reservation across a rejoin or failed registration lookup. A definitive
    removal, table shutdown or process exit ends this in-memory guarantee. *)
val request_molt : t -> string -> trigger:Librarian_lifecycle.molt_trigger -> bool

(** The table is open and the Keeper is still registered. No writer is started. *)
val accepts_molt : t -> string -> bool

(** Return [true] iff the Keeper currently has a live writer entry whose state
    is [Stopped _]. Read-only inspection: never spawns a writer. Used by Memory
    OS commits to engage the emergency hard backstop when consolidation is
    stopped. *)
val is_stopped : t -> string -> bool

(** The writers this table holds, by Keeper, with what each one shows. A
    reading only: it makes no writer. *)
val statuses : t -> (string * Librarian_writer.status) list

(** Sample one entry without creating or queueing a writer. *)
val observe : t -> string -> Librarian_writer.observation

(** Wait for an existing open writer to finish publishing. Never creates a
    writer, waits for boot, or posts a request. A caller still needs fresh
    observations of the table before and after its read. *)
val await_publication : t -> string -> unit

(** The writers this table holds, by Keeper, with what each one holds
    (§12). A reading only, as {!statuses}. *)
val held : t -> (string * Librarian_writer.held) list
