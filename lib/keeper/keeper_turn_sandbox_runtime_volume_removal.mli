(** Removing the Apple volumes of a Keeper that is gone, and finishing a
    removal that stopped halfway before a new Keeper of its name boots.

    [Keeper_turn_sandbox_runtime] includes this module. *)

val remove_apple_keeper_volumes_for_workspace_with :
  run:(timeout_sec:float -> string list -> Unix.process_status * string * string) ->
  timeout_sec:float ->
  base_path:string ->
  keeper_name:string ->
  ?sandbox_image:string ->
  unit ->
  (unit, string) result
(** Deletes this workspace's own volumes and releases its claim on a legacy
    one, which stays. {!Keeper_microvm_volume_record} is marked before the
    first volume is touched, when it can be written, and settled when all of it is done, so a removal
    that failed or was refused is left marked. *)

val finish_apple_volume_removal_with :
  run:(timeout_sec:float -> string list -> Unix.process_status * string * string) ->
  timeout_sec:float ->
  base_path:string ->
  keeper_name:string ->
  created_at:string ->
  sandbox_image:string ->
  (unit, string) result
(** Deals with what an earlier Keeper of this name left before the one created
    at [created_at] boots, and does nothing when it left nothing. The caller
    has already removed the earlier Keeper's guests.

    A removal marked unfinished runs again. [Error] when the
    workspace-scoped volume is still there: it could not be deleted, or no
    record says it was the removed Keeper's, and then it is not deleted. A
    claim on a legacy volume that could not be released is a warning, because
    a new Keeper does not start on that volume. *)
