(** Currently configurable builtin exact-output routes outside a Keeper turn.
    Each is one [\[runtime.exact_output_lanes.<id>\]] table and one row of the
    standalone-lane projection. Retained observations have the independent
    {!Lane_run_identity.t} vocabulary; route removal cannot erase that history.

    [Runtime_config_load.exact_lane] is this type. [Exact_lane_run_registry.lane] is its
    own type without [Verifier], and
    [run_identity] matches every current route explicitly, so adding one must
    state its original observation identity. *)

(** [all] (derived) lists every lane once, in declaration order. *)
type t =
  | Librarian
  | Hitl_auto_judge
  | Board_attention
  | Verifier
  | Candle_appraiser
  | Librarian_memory
  | Workspace_memory_curator  (** The lane the World Memory curator asks through. *)
  | Workspace_memory_reader
      (** The lane a Keeper's question about shared memory goes through
          ({!Workspace_memory_reader}). *)
[@@deriving enumerate]

val to_id : t -> string
(** Current route's table/projection key, derived from {!run_identity}. *)

val run_identity : t -> Lane_run_identity.t
(** Observation identity of this current builtin route. The converse is not
    an execution/configuration capability: retained records can outlive a route. *)

val equal : t -> t -> bool

val of_id : string -> t option
(** The lane whose {!to_id} is the argument. An id no lane has is [None]. *)

val states_output_limit : t -> bool
(** Whether the lane runs only with [max_output_tokens] in its table. *)

val on_by_default : t -> bool
(** Whether the lane is on while runtime.toml does not say [enabled] of it,
    with a table or without one. *)

type obligation =
  | Required
  | Optional

val obligation : t -> obligation
(** Whether a server may run without the lane. This is the one place that
    says so: the exact-output registry refuses a publication or a config
    commit that leaves a [Required] lane without an admitted slot, and the
    standalone-lane projection draws the same answer. *)

val admission_class : t -> Llm_provider.Admission_class.t
(** The queue the lane's requests join while the permits of their account are
    all held: [Standard] for an answer other work waits on, [Background] for
    memory upkeep. A running request is never preempted. *)

type caller_lane =
  | Interactive_chat  (** A Keeper turn a person's message opened. *)
  | Keeper_work
      (** Any other Keeper turn, and the walks that run on a Keeper's account. *)
  | Lane_addon  (** An exact request of a Lane Add-on. *)
  | Standalone of t

val admission_class_of_caller : caller_lane -> Llm_provider.Admission_class.t
(** The queue a caller's requests join. Only [Interactive_chat] is [Priority]. *)

val admission :
  caller_lane -> Llm_provider.Admission_class.t * Llm_provider.Slot_scheduler.background_flow option
(** A stable flow per background lane, shared across Keepers and model
    candidates. Foreground callers have no background flow. *)

val required_ids : string list
(** The {!to_id} of every [Required] lane, in {!all} order: the
    [required_lane_ids] the exact-output registry is published with. *)
