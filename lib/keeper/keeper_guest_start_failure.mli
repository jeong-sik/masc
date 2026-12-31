(** The last start of a Keeper's guest, when it failed.

    A guest that does not start gets no request, so the lane keeps no record
    of it ({!Keeper_sandbox_remote.lane_standing}), and what the lane does
    record is no answer to it: a failed start can leave the previous guest
    running, and that one still answers a reader. Kept for the life of this
    process. *)

type t =
  { at : float
  ; endpoint : string  (** the guest's name *)
  ; detail : string
  }

val keep :
  base_path:string -> keeper_name:string -> endpoint:string -> detail:string -> unit
(** The guest did not start. Replaces an earlier failure. *)

val clear : base_path:string -> keeper_name:string -> unit
(** The guest started, or the Keeper was torn down and wants none. *)

val find : base_path:string -> keeper_name:string -> t option
(** Reads one in-memory list, so it is safe on every status read. *)
