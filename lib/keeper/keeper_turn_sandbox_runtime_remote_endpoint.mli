(** The remote endpoint a microvm guest is reached through: the check that a
    keeper runs a microvm profile, and the builder of the endpoint. The
    backend decides the delivery ({!Keeper_microvm_backend.request_delivery}):
    the published socket of an Apple guest, a verified Firecracker vsock
    generation, or the shim exec prefix of a container runtime.

    [Keeper_turn_sandbox_runtime] includes this module. *)

open Keeper_meta_contract

val microvm_profile_check :
  keeper_meta -> (unit, string) result

val build_microvm_endpoint :
  config:Workspace_utils_backend_setup.config ->
  meta:keeper_meta ->
  uid:int ->
  gid:int ->
  container_name:string ->
  identity_environment:(string * string) list ->
  ?timeout_sec:float -> ?turn:Keeper_turn_sandbox_runtime_record.t -> unit ->
  (Keeper_sandbox_remote.t, string) result
