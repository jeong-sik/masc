(** Typed review-admission refusals raised before any provider turn is sent.

    Replaces string-matched [Agent_core.Error.InvalidConfig { field = ... }]
    signals across [Keeper_turn_driver], [Workspace_metric_hooks],
    [Anti_rationalization], and [Completion_authority_agent]. *)

type t =
  | Verifier_runtime_unsuitable of { detail : string }
      (** The selected verifier slot cannot run this submission (for example a
          deferred lane or incompatible submitted media). Not a provider-lane
          outage. *)
  | Verifier_exact_slot_unadmitted of { detail : string }
      (** The verifier exact lane itself has no admitted slot for this
          candidate kind. Blocks the verifier lane until configuration changes. *)
  | Review_execution_owner_unavailable of { detail : string }
      (** Local review execution ownership or journal storage could not be
          bound before dispatch. Not a provider-lane outage. *)

val equal : t -> t -> bool
val field : t -> string
val detail : t -> string
val to_string : t -> string
val is_lane_blocking : t -> bool
val core_error : t -> Agent_core.Error.t
val of_core_error : Agent_core.Error.t -> t option
