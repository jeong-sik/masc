(** Callbacks that a module tells about its own changes.

    [add] and [current] may run outside Eio, from any domain. A mutex guards
    the list only: the owner takes [current] and calls the callbacks itself, so
    none of them runs under the lock and each owner decides what a callback
    that raises means. *)

type 'callback t

val create : unit -> 'callback t

val add : 'callback t -> 'callback -> (unit -> unit)
(** Adds a callback. The returned function removes this one addition and may be
    called again without effect. *)

val current : 'callback t -> 'callback list
(** The callbacks, latest addition first. *)
