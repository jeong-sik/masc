(** Durable handoff eligibility per seat name: an active person's User_id or
    an invited player's name. The state file is keyed by that name, so a
    renewed invite under the same name keeps an explicit departure; a seat
    with no record starts [Connected]. Explicit departure keeps the
    invitation valid for reopen. Every caller holds the seat {!lock}
    through the associated DOS ownership effect. I/O runs off the Eio
    scheduler; unreadable state fails. *)
type t = Connected | Departed

type lock
(** Proof that the caller holds the seat lock of a workspace. The lock
    serializes who sits at the shared machine: participation records, the
    controller handoff and the holder checks that decide it. It is a file
    lock under the workspace's [.masc/play/], so it excludes other fibers and
    other processes of the same workspace. Only {!with_lock} makes one. *)

val with_lock : base_path:string -> (lock -> 'a) -> ('a, string) result
(** Run [f] while holding the seat lock of [base_path]'s workspace. [Error]
    when the lock directory cannot be prepared or the lock cannot be taken;
    [f] did not run. A release failure after [f] completed is logged and
    [f]'s value is returned. *)

val read_for_seat : lock:lock -> base_path:string ->
  name:string -> (t, string) result

val write_for_seat : lock:lock -> base_path:string ->
  name:string -> t -> (unit, string) result
(** A committed participation write announces Play seat invalidation. *)
