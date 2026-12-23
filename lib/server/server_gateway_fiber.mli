(** One supervised fiber of a chat gateway: it runs under its owner's switch
    and can be stopped alone, without failing that switch. *)

type t

type body = sw:Eio.Switch.t -> is_stopped:(unit -> bool) -> unit
(** [sw] fails when the fiber is stopped. [is_stopped] is already true then,
    so a body can tell a stop from a failure of its own. *)

val start :
  sw:Eio.Switch.t ->
  register:(t -> unit) ->
  unregister:(t -> unit) ->
  on_stopped:(unit -> unit) ->
  body ->
  unit
(** Fork [body] under [sw] and return at once: the fiber yields before
    [body], so a caller never waits for the opening network I/O. [register]
    runs before the fork and [unregister] once the fiber is over, whichever
    way it ended. [on_stopped] runs when {!cancel} ended it. A body stopped
    before it began does not run. *)

val cancel : t -> unit
(** Ask the fiber to stop. Never waits, so a switch's release may call it. *)

val await : t -> unit
(** Wait until the fiber is over and unregistered. *)

val with_lifecycle_lock : Eio.Mutex.t -> (unit -> 'a) -> 'a
(** Serialize the start, stop and reload of a gateway. An exception releases
    the mutex and does not poison it, and a caller outside an Eio fiber, such
    as a unit test, runs without it. *)
