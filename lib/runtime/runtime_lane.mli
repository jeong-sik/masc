(** Runtime lane — ordered candidate list for keeper turn failover.

    [id] is the lane's own name, the [\[runtime.orders.<name>\]] or
    [\[runtime.lanes.<name>\]] table key. It is chosen by the operator and
    carries no structure; a keeper assignment or a route id names it to walk
    the lane. A lane is a list of steps, and a step is the runtime ids
    ("provider.model" binding keys) that answer with one model, one per
    account. A lane of [\[runtime.lanes\]] is a single step.  The [Runtime]
    module resolves ids to materialized runtimes, keeping this module free of
    the [Runtime] dependency cycle. *)

(** Where a walk enters one step.

    - [Fixed]: every Keeper walks the step in declared order from index 0.
    - [Spread_by_keeper]: each Keeper starts at a deterministic cyclic rotation
      of the step derived from its Keeper name, distributing concurrent
      Keepers sharing one lane across distinct accounts while keeping each
      Keeper sticky to its own and preserving the full failover walk. A
      rotation never leaves its step, so the order of the models stays as
      written. Callers without a Keeper name keep the declared order. *)
type order =
  | Fixed
  | Spread_by_keeper
[@@deriving show, eq]

val order_to_string : order -> string
val order_of_string : string -> order option

type step =
  { runtime_ids : string list
  ; order : order
  }
[@@deriving show, eq]

type t =
  { id : string
  ; steps : step list
  }

(** A lane of one step. *)
val make : ?order:order -> id:string -> string list -> t

val of_steps : id:string -> step list -> t
val id : t -> string
val steps : t -> step list

(** [Spread_by_keeper] when any step spreads. *)
val order : t -> order

(** The lane with only the runtime ids [keep] takes. A step left with none is
    dropped; the others stay where they are. *)
val filter : keep:(string -> bool) -> t -> t

val ordered_candidates : t -> string list
val ordered_candidates_for : ?keeper_name:string -> t -> string list

(** The candidates one walk may call, in the order it starts from: the
    assignment's own, then the spare lane's ([\[runtime\].spare]) that the
    assignment does not already name. The parts stay apart so a caller can
    tell a spare candidate from an own one. *)
type walk = private
  { own : string list
  ; spare : string list
  }

(** The assignment's candidates alone, as {!ordered_candidates_for} orders them. *)
val own_walk : ?keeper_name:string -> t -> walk

(** [lane]'s candidates, then [spare]'s in [spare]'s own order, each once,
    keeping only the spare candidates [admit] takes. *)
val with_spare : ?keeper_name:string -> admit:(string -> bool) -> t -> spare:t -> walk

(** [own], then [spare]. *)
val walk_ids : walk -> string list

(** Whether the assignment itself names [runtime_id]. *)
val is_own : walk -> string -> bool

(** Whether [runtime_id] may lead an image turn's media walk, given the order
    [ordered] the walk dispatches in: an own candidate may, and a spare
    candidate only when [ordered] already puts it ahead of every own one. While
    an own candidate stands ahead, an image turn does not go to a spare
    candidate first. *)
val may_lead_media_walk : walk -> ordered:string list -> string -> bool
