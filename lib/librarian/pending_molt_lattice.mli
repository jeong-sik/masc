(** The molt requests a Librarian holds until it can ask, as a join
    semilattice.

    A molt request arrives while an ask is in flight, while no lane is
    declared or while the writer is stopped, and is held until the Librarian
    can ask. The holder used to be one [molt_trigger option] that the newest
    structural trigger overwrote: a [Compaction_epoch_advanced] followed by a
    [Synthesis_cycle_completed] before the ask settled kept only the
    synthesis (#54391 review). This value keeps every reason instead.

    {b Components.} The latest compaction epoch (the larger [epoch_id]
    wins), whether a synthesis cycle completed, and the largest growth
    measurement (by [current_bytes], then [threshold_bytes]).

    {b Laws.} {!join} is commutative, associative and idempotent, and
    {!bottom} is its identity. So any arrival order and any duplication of
    the same requests give the same value, both in the machine state and in
    the writer's coalescing mailbox, which merges by compare-and-set retries.

    {b Dispatch.} One molt ask discharges every held reason: the reasons
    fire the same consolidation, and the trigger names only the ask's label.
    {!primary} picks that label. A structural trigger always ranks above the
    conditional growth request, and a compaction ranks above a synthesis
    because it carries the epoch. *)

type growth =
  { current_bytes : int
  ; threshold_bytes : int
  }

type t = private
  { compaction_epoch : int option
  ; synthesis_completed : bool
  ; growth : growth option
  }

val bottom : t
val is_bottom : t -> bool
val equal : t -> t -> bool

(** [leq a b] is the lattice order: [join a b = b]. *)
val leq : t -> t -> bool

val of_trigger : Librarian_lifecycle.molt_trigger -> t
val join : t -> t -> t

(** [latch held trigger] is [join held (of_trigger trigger)]. *)
val latch : t -> Librarian_lifecycle.molt_trigger -> t

(** Every held reason, compaction first, then synthesis, then growth. Empty
    exactly when the value is {!bottom}. *)
val triggers : t -> Librarian_lifecycle.molt_trigger list

(** The first of {!triggers}: the label of the molt ask that discharges them
    all. *)
val primary : t -> Librarian_lifecycle.molt_trigger option

(** The value with the growth request removed and the structural reasons
    kept. Used when a held growth request is no longer needed because Memory
    shrank below its threshold. *)
val without_growth : t -> t

(** Whether a structural reason (compaction or synthesis) is held. *)
val has_structural : t -> bool

(** The held reasons as a JSON list of {!Librarian_lifecycle.molt_trigger_to_json}
    values, in {!triggers} order. *)
val to_json : t -> Yojson.Safe.t
