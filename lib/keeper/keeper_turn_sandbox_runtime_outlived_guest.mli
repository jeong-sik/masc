(** A guest that outlived the server that booted it.

    An Apple guest keeps running across a server upgrade, and its agent is the
    program it was booted with. The new server sends such an agent no request
    ([Keeper_guest_socket.Other_source]), so nothing reaches the guest until it
    is replaced. *)

val replace_guest_of_another_build :
  timeout_sec:float -> Keeper_turn_sandbox_runtime_record.t -> (unit, string) result
(** See {!Keeper_turn_sandbox_runtime.replace_guest_of_another_build}. *)
