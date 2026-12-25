(** Reads the old Apple volumes of this workspace's Keepers, and deletes the
    ones the operator names. {!Keeper_microvm_old_volumes} decides which may go;
    each is judged again right before its deletion.

    The caller holds {!Keeper_turn_sandbox_runtime_registry.with_microvm_inventory_lock},
    so that no Keeper of this server starts in between. A server of another
    workspace is not held: Apple's container refuses to delete a volume that a
    container uses. *)

type run = timeout_sec:float -> string list -> Unix.process_status * string * string

type listed =
  { keeper_name : string
  ; old : Keeper_microvm_old_volumes.t
  }

type listing =
  { volumes : listed list
  ; unreadable_records : (string * string) list
      (** Keepers whose record cannot be read, and why. The leftovers it names
          are not among [volumes]. *)
  }

val read :
  run:run -> timeout_sec:float -> base_path:string -> image:string -> (listing, string) result
(** The Keepers are the ones this workspace has a record of, and every one a
    volume of the older name is there for. [image] is what the helper runs that
    reads the marker of such a volume. *)

type outcome =
  | Deleted
  | Not_listed  (** No Keeper here left a volume of that name, or it is gone. *)
  | Held of Keeper_microvm_old_volumes.obstacle list
  | Failed of string

val delete :
  run:run ->
  timeout_sec:float ->
  base_path:string ->
  image:string ->
  volumes:string list ->
  (string * outcome) list
(** One outcome for each name. Build volumes go first: without its work volume
    a build volume is not judged here. *)

val workspace_is_gone :
  run:run ->
  timeout_sec:float ->
  base_path:string ->
  image:string ->
  volume:string ->
  workspace:string ->
  at:string ->
  (unit, string) result
(** The operator says that [workspace], named on [volume], does not come back.
    Written on the volume as having left. [Error] when a folder is at that path,
    or the volume does not name it. A workspace that uses the volume again takes
    it back. *)
