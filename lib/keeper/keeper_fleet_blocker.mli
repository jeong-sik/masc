(** The first reason the keeper fleet is short of what it is configured to
    run, as the fleet scan reports it in [blocker].

    The scan checks them in the order of this type and names the first that
    holds. *)

type t =
  | Keeper_bootstrap_disabled
      (** Keeper boot is switched off and no keeper can take a turn. *)
  | No_executable_keeper_fibers  (** No keeper fiber can run a turn. *)
  | Turn_configuration_error
      (** A keeper's turn configuration is invalid, and retrying will not
          change it. *)
  | Reaction_capacity_below_target
      (** Fewer keepers can react than the fleet is configured for. *)
  | Active_task_owner_without_executable_fiber
      (** A keeper that owns an active task has no fiber that can run it. *)
  | Active_task_owner_unresolved
      (** Active work has an assignee with no identified Keeper or client.
          Its execution state is unknown. *)
  | Durable_paused_autoboot_enabled
      (** Keepers set to boot on their own are held by a durable pause. *)

val wire_name : t -> string

val reading_schema : string
(** The [schema] the fleet scan writes on its section of [/health?full=1]. *)
