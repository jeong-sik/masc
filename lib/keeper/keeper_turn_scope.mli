(** Producer-owned identity of a top-level Keeper execution, and the Keeper it
    belongs to. Display counters can repeat across attempts; a fresh scope
    distinguishes those executions.

    The scope names its Keeper, so an event published on a scoped bus is that
    Keeper's whatever name the runtime gave its agent: a native turn's agent
    is [agent_core-<runtime>] (RFC keeper-events-reach-their-readers D1). *)
type t

val create : keeper_turn_id:int -> keeper_name:string -> t
(** A [keeper_name] that is not an engine name is logged, and the scope names
    no Keeper: no reader rule can name a reader for it, so the bridge does
    not send the turn's events. *)

val turn_id : t -> int
val bus : Agent_core.Event_bus.t -> scope:t -> Agent_core.Event_bus.t
val filter : t -> Agent_core.Event_bus.filter

val actor_scope : Authz_types.Engine_name.t -> Agent_core.Caller_scope.t
(** The scope of an event a Keeper caused outside its turn's bus, such as its
    audit entry: it names the Keeper and no turn. *)

(** What a scope this module made says. *)
type decoded =
  | Turn of { keeper : Authz_types.Engine_name.t option; keeper_turn_id : int }
      (** [keeper] is [None] when the turn's Keeper name is not an engine name. *)
  | Actor of Authz_types.Engine_name.t

val decode : Agent_core.Caller_scope.t -> (decoded, string) result
(** Strict: missing, foreign or malformed scope values are errors, never
    guessed counters or Keepers. *)

val keeper_turn_id : Agent_core.Caller_scope.t -> (int, string) result
(** The display counter of a [Turn] scope; an [Actor] scope names no turn and
    is an error here. *)
