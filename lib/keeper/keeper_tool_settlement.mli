(** What the tool's producer can verify at dispatch time. A client response
    and a pending request can both be delivered before the work finishes. *)
type t = Succeeded | Failed | Unsettled

val of_command : Keeper_command_result.t -> t
(** Only an observed process exit of zero proves command success. *)

val of_result : Tool_result.result -> t
(** Interpret typed handler results before delivery. A failed transport
    whose command might have run yields [Unsettled]. *)
