(** The last start of a Keeper's guest, when it failed.

    A guest that does not start gets no request, so the lane keeps no record
    of it ({!Keeper_sandbox_remote.lane_standing}), and what the lane does
    record is no answer to it: a failed start can leave the previous guest
    running, and that one still answers a reader. Only a start that succeeds
    clears it. Kept for the life of this process. *)

type t =
  { at : float
  ; endpoint : string  (** the guest's name *)
  ; detail : string
  }

val record :
  base_path:string -> keeper_name:string -> endpoint:string -> ('a, string) result -> unit
(** The outcome of the start a Keeper's command takes: [Error] is kept, [Ok]
    clears an earlier one. *)

val find : base_path:string -> keeper_name:string -> t option
(** Reads one in-memory list, so it is safe on every status read. *)
