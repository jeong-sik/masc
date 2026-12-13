(** The molt requests a Librarian holds until it can ask, as a join
    semilattice.

    A molt request arrives while an ask is in flight, while no lane is
    declared or while the writer is stopped, and is held until the Librarian
    can ask. A request of one kind never replaces a held request of the
    other kind (#54391 review); within a kind the larger value is kept.

    {b Components.} The latest compaction epoch (the larger [epoch_id]
    wins) and the largest growth measurement (by [current_bytes], then
    [threshold_bytes]).

    {b Laws.} {!join} is commutative, associative and idempotent, and
    {!bottom} is its identity. So any arrival order and any duplication of
    the same requests give the same value, both in the machine state and in
    the writer's coalescing mailbox, which merges by compare-and-set retries.

    {b Dispatch.} One molt ask discharges every held reason: the reasons
    fire the same consolidation, and the trigger names only the ask's label.
    {!primary} picks that label. The compaction trigger always ranks above
    the conditional growth request. *)

type growth =
  { current_bytes : int
  ; threshold_bytes : int
  }

type t = private
  { compaction_epoch : int option
  ; growth : growth option
  }

val bottom : t
val is_bottom : t -> bool
val equal : t -> t -> bool

(** [leq a b] is the lattice order: [join a b = b]. *)
val leq : t -> t -> bool

val of_trigger : Librarian_lifecycle.molt_trigger -> t
val join : t -> t -> t

(** The merged mailbox and whether this successful publication needs
    a wake. A failing compare-and-set discards both and recomputes. *)
val offer : t -> Librarian_lifecycle.molt_trigger -> t * bool

type dispatch = Before_follow | Followed

(** Before the fiber change, recover all three sources of unissued
    work. Afterwards the published state alone owns the remaining work. *)
val recover : dispatch -> before:t -> taken:t -> published:t -> t

(** [latch held trigger] is [join held (of_trigger trigger)]. *)
val latch : t -> Librarian_lifecycle.molt_trigger -> t

(** Every held reason, compaction first, then growth. Empty
    exactly when the value is {!bottom}. *)
val triggers : t -> Librarian_lifecycle.molt_trigger list

(** The first of {!triggers}: the label of the molt ask that discharges them
    all. *)
val primary : t -> Librarian_lifecycle.molt_trigger option

type 'lane plan =
  | Hold of t
  | Launch of 'lane * Librarian_lifecycle.molt_trigger

(** Recheck the conditional growth reason. A structural reason never
    lapses. Without a lane, keep the remaining work until a later event. *)
val schedule : needed:(growth -> bool) -> 'lane option -> t -> 'lane plan

(** The value with the growth request removed and the structural reasons
    kept. Used when a held growth request is no longer needed because Memory
    shrank below its threshold. *)
val without_growth : t -> t

(** The held reasons as a JSON list of {!Librarian_lifecycle.molt_trigger_to_json}
    values, in {!triggers} order. *)
val to_json : t -> Yojson.Safe.t

(** Single-consumer mailbox. Only the owner takes or seals, after which
    [carry] is stable for every contender to create the successor. *)
module Mailbox : sig
  type mailbox

  val create : t -> mailbox * bool
  (** The initial work and whether a wake must precede lane discovery. *)

  val send : mailbox -> Librarian_lifecycle.molt_trigger -> bool option
  (** [None] asks the sender to retry against the registry. [Some wake]
      confirms the offer and tells the sender whether to enqueue a wake. *)

  val take : mailbox -> t
  val seal : mailbox -> pending:t -> unit
  val sealed : mailbox -> bool
  val carry : mailbox -> t
end
