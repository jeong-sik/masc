(** Removing the Apple volumes of a Keeper that is gone, and what a new Keeper
    of its name does when that removal stopped halfway.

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

    No work volume is deleted here: a version that does not read the record may
    have started a later Keeper on it, and that Keeper's files look the same.
    After an unfinished removal the volumes still there go on the record's list
    of leftovers, and the new Keeper starts empty on another one. [Error] when
    the record names a Keeper created at another time and the workspace-scoped
    volume is there: that Keeper's removal was never recorded, so the operator
    says whose files they are. *)
