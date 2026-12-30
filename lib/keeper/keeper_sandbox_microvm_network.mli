(** What each runtime is told about the network of a guest it boots.

    [Keeper_sandbox_microvm] includes this module. *)

val policy_proxy_unknown : string
(** Why a policy guest whose lane has no listener does not boot. *)

val apple_network_args :
  dns:string option ->
  policy_environment:(string * string) list ->
  Keeper_microvm_boot_plan.network -> (string list, string) result

val network_args_for :
  Keeper_microvm_backend.container ->
  dns:string option ->
  Keeper_types_profile_sandbox.network_mode ->
  (string list, string) result
