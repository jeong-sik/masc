(** Tells the operator that the accounts of the running server stopped.

    Once the server cannot trust its authorization records any more, it refuses
    everyone, Admins too, until it is started again. No screen and no route can
    say so then: each of them needs an account. The server log and the desktop of
    the host still can. *)

(** [install ~sw ~zone ~tell_operator] calls [tell_operator] once, on a fiber of
    [sw], when a write leaves [zone] untrusted ({!Authz_zone.Stopped}), or at
    once when an earlier write did: the server signs people in while the rest of
    it is still starting. Only a start reads the files again, so a later stop is
    the same one and is not told. What [tell_operator] raises is logged. *)
val install
  :  sw:Eio.Switch.t
  -> zone:Authz_zone.t
  -> tell_operator:(Authz_zone.uncertain -> unit)
  -> unit

(** Writes the reason, with the paths of the files, to the server log as an
    error, and posts a desktop notice that says what to do
    ({!Notify.notify_operator}). *)
val tell_operator : Authz_zone.uncertain -> unit
