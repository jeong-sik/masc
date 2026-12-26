(** Reads the old Apple volumes of this workspace's Keepers, and deletes the
    ones the operator names. {!Keeper_microvm_old_volumes} decides which may go;
    each is judged again right before its deletion. The record must still be
    the one judged after the container and claim probes return. A change
    during deletion prevents writing the old decision to the new record.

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
  ; still_marked_gone : (string * string) list
      (** Keepers with a volume of a workspace that was said to be gone and is there
          again, when that could not be written, and why. Once the workspace is out
          of sight, the volume can be deleted. *)
  }

val read :
  run:run ->
  timeout_sec:float ->
  base_path:string ->
  image:string ->
  keeper_here:(string -> (bool, string) result) ->
  (listing, string) result
(** The Keepers are the ones this workspace has a record of, and every one a
    volume of the older name is there for. [image] is what the helper runs that
    reads the marker of such a volume. [keeper_here]: whether this workspace has
    a Keeper of that name now. *)

type left_volumes =
  { sizes : (string * (int, string) result) list
      (** Every volume a Keeper here left, and how many bytes it takes. *)
  ; records_not_read : (string * string) list
      (** Keepers whose record cannot be read, and why. What they left is not
          among [sizes]. *)
  }

val left_volumes :
  run:run ->
  timeout_sec:float ->
  base_path:string ->
  on_disk:(string -> (int, string) result) ->
  (left_volumes, string) result
(** {!Keeper_microvm_old_volumes.left_here} for every Keeper this workspace has a
    record of. Starts no helper and does not need the lock. *)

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
  keeper_here:(string -> (bool, string) result) ->
  volumes:string list ->
  (string * outcome) list
(** One outcome for each name, which the server log gets too. Build volumes go
    first: without its work volume a build volume is not judged here. A work
    volume is held while its build volume is there. *)

val workspace_is_gone :
  run:run ->
  timeout_sec:float ->
  base_path:string ->
  image:string ->
  keeper_here:(string -> (bool, string) result) ->
  volume:string ->
  workspace:string ->
  at:string ->
  (unit, string) result
(** The operator says that [workspace], listed with [volume], does not come back.
    Written on a volume of the older name as having left; a workspace that uses
    the volume again takes it back. For another volume it is written in the
    Keeper's record. [Error] when a folder is at that path, or the volume is not
    listed with it. *)
