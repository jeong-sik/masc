(** The patchbay wakes a Keeper has not taken yet ([Query.patchbayQueuedWakes]).

    A cable that wakes a Keeper asks the schedule ledger for a one-shot wake.
    The ledger marks that schedule [Succeeded] when the wake is handed to the
    Keeper's queue, not when a turn reads it, so a wake can sit in the queue
    under a succeeded schedule. This field lists the wakes of the saved
    patches' cables that are still in the queue of the Keeper they name, at the
    time of the call. Nothing is stored here: the ledger says which cable asked
    for a schedule and the Keeper's queue says whether its wake is pending.

    A wake stays pending until the turn that took it ends, so a wake a running
    turn is reading is listed too. A patch that is switched off still answers
    for the wakes its cables sent before. A wake of a patch file the server
    refuses, or of a cable the saved patch no longer holds, is not listed: no
    saved cable answers for it.

    Two pending wakes are not listed. Only the queue of the Keeper a schedule
    names is read, so a wake an operator moved to another Keeper's queue is
    missed. And the ledger forgets a finished schedule after its retention
    window, so a wake that outlives its schedule's ledger row is missed.

    @stability Evolving *)

type queued_wake =
  { patch_id : string
  ; cable_id : string
  ; schedule_id : string
  ; keeper_name : string
  ; queued_at : float
      (** When the wake entered the Keeper's queue (Unix seconds). *)
  }

type unread_queue =
  { unread_keeper : string
  ; detail : string
  }
(** A Keeper whose queue could not be read. Its wakes are not in [queued], and
    that says nothing about whether they are pending. *)

type reading =
  { queued : queued_wake list
      (** Longest waiting first. Ties fall back to [schedule_id]. *)
  ; unread_queues : unread_queue list  (** By Keeper name. *)
  }

type outcome =
  | Reading of reading
  | Ledger_unreadable of string
      (** The ledger's bytes yield no state. The detail says why. *)

val queued_of_state :
  readable:(Schedule_domain.schedule_request -> bool) ->
  cables:(string * string) list ->
  read_queue:(string -> (Keeper_event_queue.t, string) result) ->
  Schedule_store.state ->
  reading
(** [cables] are the [(patch_id, cable_id)] pairs of the saved patches.
    [read_queue] is asked once for each Keeper a candidate schedule names. A
    schedule is a candidate when the patchbay asked for it on behalf of one of
    [cables] and it is not cancelled: a cancelled schedule's wake left in a
    queue is a withdrawn remainder, as the schedule list reads it. A candidate
    is listed when the queue holds a pending wake of the same schedule
    instance. A shared wake has one row for each contributing saved cable, with
    the same schedule and arrival time on all of them. *)

val read : readable:(Schedule_domain.schedule_request -> bool) -> Workspace_utils.config -> outcome
(** {!queued_of_state} over the saved patch files, the schedule ledger and
    each named Keeper's queue as the server holds them now. *)

val make_field :
  read:('ctx -> (outcome, string) result) -> ('ctx, unit) Graphql.Schema.field
(** A [read] that returns [Error] is answered with a GraphQL error. Must be
    called once: it registers union members. *)
