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
    first volume is touched and settled when all of it is done, so a removal
    that failed or was refused is left marked. *)

val finish_apple_volume_removal_with :
  run:(timeout_sec:float -> string list -> Unix.process_status * string * string) ->
  timeout_sec:float ->
  base_path:string ->
  keeper_name:string ->
  sandbox_image:string ->
  (unit, string) result
(** Runs the removal again when the record is still marked, and does nothing
    otherwise. The caller has already removed the Keeper's guests. [Error]
    when a workspace-scoped volume with the removed Keeper's files is still
    there; a legacy claim that could not be released is a warning, because a
    new Keeper does not start on that volume. *)
