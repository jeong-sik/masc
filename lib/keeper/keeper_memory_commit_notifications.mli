(** In-process notifications of authoritative current-memory snapshot commits.

    This is a wake signal, not a durable event journal or a semantic approval.
    Consumers must read the current stores when processing a wake; revisions can
    arrive out of order after concurrent writers release their store locks.
    Ordinary Memory publication recovery may dispatch the same revision again.
    A plain subscriber can coalesce identical (keepers_dir, keeper_id, store,
    revision) wakes. A rewrite subscriber must also compare the proof.
    A completed dispatch is not durable subscriber delivery. *)

type store = Ordinary | Source_bound

type event =
  { keepers_dir : string
      (** Canonical physical directory, resolved before the committing writer
          acquires store locks. Consumers need no filesystem lookup in a wake. *)
  ; keeper_id : string
  ; store : store
  ; revision : int
  }

type snapshot = int * Agent_core.Checkpoint_objects.digest
type rewrite = private { before : snapshot; after : snapshot; affected : string list }
(** One installed ordinary rewrite. [affected] is the set of ordinary
    memory ids added, removed or named as successors, in lexical order.
    The revisions and exact file digests establish continuity. *)

val subscribe : (event -> unit) -> (unit -> unit)
(** Register a callback and return an idempotent unsubscribe function. Callbacks
    run synchronously on the committing caller's domain, outside the memory
    stores' locks and this module's registry lock. They must only enqueue a wake:
    no filesystem reads, model work, blocking or yielding operations.

    An unsubscribe racing an already-started dispatch may leave one in-flight
    callback. A lifecycle owner must also disregard wakes after shutdown. *)

val subscribe_with_rewrites : (event -> rewrite option -> unit) -> (unit -> unit)
(** Same wake, delivery and callback restrictions as [subscribe].
    A consumer may retain an already captured ordinary input only when
    [before] matches its last snapshot exactly and none of its dependencies
    changed. No input can be inferred from a wake.
    [None] requires invalidating a dependent in-flight request even for
    a revision previously announced with a proof. *)

val rewrite :
  before:snapshot -> after:snapshot -> effects:Librarian_effects.t -> rewrite option
(** Project one ordinary snapshot change into its two images and affected
    ordinary IDs. [None] unless versions are adjacent and digests differ.
    The store exposes this proof only after confirming installation. *)

val notify_ordinary :
  keepers_dir:string -> keeper_id:string -> before:snapshot option -> after:snapshot ->
  rewrite option -> unit
(** Publish an installed image once. Only a proof spanning exactly the
    writer's preceding and resulting images can travel with the notice.
    Opening, recovery and any mismatch give a bare invalidation. *)

val notify_committed : event -> unit
(** Called by snapshot persistence owners only, after a successful authoritative
    write and after releasing all store locks. Failed writes, unchanged
    commits and unchanged revalidations must not notify. Ordinary subscriber
    failures are logged. All reserved exceptions, including wrapped cancellation,
    propagate with their backtraces after the remaining subscribers run. One
    failure retains its shape. Several are reported as [Eio.Exn.Multiple].
    This does not read or depend on a journal. *)

val with_cleanup : (unit -> 'a) -> (unit -> unit) -> 'a
(** Finish publication after the write returns or raises. A lone exception
    propagates with its trace. If both raise, keep the original exception
    first and the cleanup exception second, including cancellation. *)
