(** Canonical dependency-leaf contract for one tool invocation.

    This contract depends on the standard library, JSON and the pure
    extracted Tool batch laws. Tool handlers, runtime state, providers
    and errors depend on the contract.

    @stability Evolving
    @since 0.221.0 *)

module Resource_scope : sig
  type identity
  type identity_error = Empty_namespace | Empty_key
  type access = Read | Write
  type t

  val identity : namespace:string -> key:string -> (identity, identity_error) result
  val create : access:access -> occupied:identity -> ancestors:identity list -> t

  (** The planner observes access and opaque identities. Only the producer
      resolves resource names and ancestry. *)
  val writes : t -> bool
  val occupied : t -> identity
  val ancestors : t -> identity list
  val equal_identity : identity -> identity -> bool

  val namespace_hash : identity -> int
  (** A search hint local to a plan. Collisions are valid. Only [equal_identity]
      determines identity. Keep this value out of durable invocations. *)

  val conflicts : t -> t -> bool
  (** Overlapping claims conflict when either carries [Write]. Two [Read]
      claims may overlap, including an ancestor and its descendant. Overlap
      means equal occupied identities, or one occupied identity in the other's
      ancestry; a shared ancestor alone does not make disjoint siblings overlap.
      The producer owns access classification, identity resolution and complete
      ancestry. [Read] describes this resource only, not the whole call's effect,
      permission or replay contract. A call may carry several read/write claims. *)
end

type execution_mode =
  | Concurrent
  | Serial
[@@deriving show]

val execution_mode_to_yojson : execution_mode -> Yojson.Safe.t
val execution_mode_of_yojson : Yojson.Safe.t -> (execution_mode, string) result

type failure_effect_disposition =
  | Proven_pre_effect
  | Proven_post_effect
  | Effect_outcome_unknown
[@@deriving show]

type completion =
  | Continue_after_success
  | Terminal_after_success of failure_effect_disposition
[@@deriving show]

val completion_to_yojson : completion -> Yojson.Safe.t
val completion_of_yojson : Yojson.Safe.t -> (completion, string) result

type schedule =
  { planned_index : int
  ; batch_index : int
  ; batch_size : int
  ; execution_mode : execution_mode
  }
(** Planned invocation coordinates. Resource-scoped execution preserves the
    deterministic wave index/size while admitting successors after their own
    conflicting predecessors settle. Equal wave coordinates describe a planned
    cohort; later coordinates do not impose an unrelated peer-completion
    barrier. They grant no effect, replay or permission authority. *)

module Occurrence : sig
  (** Exact canonical citation, never an effect/approval/replay capability.
      Construction wraps already-selected journal identities without minting. *)
  type t
  type error = Empty_run_id | Empty_node_id | Padded_run_id | Padded_node_id
  val of_strings : run_id:string -> node_id:string -> (t,error) result
  val run_id : t -> string
  val node_id : t -> string
  val equal : t -> t -> bool
  val compare : t -> t -> int
end

module Batch_id : sig
  (** One admitted cohort in one pass of the scheduler. Observational only.
      A retry of the same plan is a different cohort. *)
  type t
  val create : unit -> (t, string) result
  val to_string : t -> string
  val of_string : string -> t option
end

type batch_observation =
  | Batch_unknown
  | Direct_call
  | Scheduled_batch of Batch_id.t

module Invocation : sig
  type t

  val create
    :  tool_use_id:string
    -> turn:int
    -> schedule:schedule
    -> completion:completion
    -> t

  val create_direct :
    tool_use_id:string -> turn:int -> schedule:schedule -> completion:completion -> t
  (** A host invocation made outside the Agent Core scheduler. *)

  val of_occurrence : Occurrence.t -> tool_use_id:string -> turn:int ->
    schedule:schedule -> completion:completion -> t
  val occurrence : t -> Occurrence.t option
  (** [None] is an explicitly non-journalled invocation. *)
  val tool_use_id : t -> string
  val turn : t -> int
  val schedule : t -> schedule
  val completion : t -> completion
  val planned_index : t -> int
  val batch : t -> batch_observation
  val observe_batch : Batch_id.t -> schedule:schedule -> t -> t
  (** Bind a scheduler observation after resolving the canonical invocation.
      A replay with a different schedule retains its original coordinates
      and does not claim membership in the new cohort. *)
end
