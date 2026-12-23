(** Whether a Keeper's lifecycle gates are open, read from the workspace's
    switches and the Keeper's own activation mode. *)

(** Global lifecycle kill-switches from their owning readers
    ({!Env_config_keeper.KeeperReactive.enabled} for reactive turns, and
    {!Env_config_keeper.KeeperBootstrap.enabled} governing
    autonomous and proactive). Both default to [true]. *)
val global : unit -> Keeper_lifecycle_gate.flags


(** [enabled gate m] is [true] when both the workspace's switch for [gate] and
    [m]'s activation mode allow it. A reader that needs only what the Keeper
    declared reads [m.activation_mode] and shows it under that name. *)
val enabled : Keeper_lifecycle_gate.gate -> Keeper_meta_contract.keeper_meta -> bool
