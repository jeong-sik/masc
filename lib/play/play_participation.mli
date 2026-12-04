(** Durable handoff eligibility per seat name: an active person's User_id or
    an invited player's name. The state file is keyed by that name, so a
    renewed invite under the same name keeps an explicit departure; a seat
    with no record starts [Connected]. Explicit departure keeps the
    invitation valid for reopen. Every caller must retain its Auth admission
    through the associated DOS ownership effect. I/O runs off the Eio
    scheduler; unreadable state fails. *)
type t = Connected | Departed

val read_for_seat : transaction:Auth.credential_transaction -> base_path:string ->
  name:string -> (t, string) result

val write_for_seat : transaction:Auth.credential_transaction -> base_path:string ->
  name:string -> t -> (unit, string) result
(** A committed participation write announces Play seat invalidation. *)
