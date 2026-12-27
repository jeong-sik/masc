(** Callbacks that a module tells about its own changes.

    A list is one atomic value, so it may be used outside Eio and from any
    domain, and no callback runs under a lock of the list. *)

type 'callback t

val create : unit -> 'callback t

val add : 'callback t -> 'callback -> (unit -> unit)
(** Adds a callback. The returned function removes this one addition and may be
    called again without effect. *)

val notify : ?keeper_name:string -> 'callback t -> name:string -> ('callback -> unit) -> unit
(** [notify t ~name tell] gives each callback to [tell], latest addition first.
    The owner calls it once its change has happened, so a callback must not
    block or suspend. What a callback raises, a cancellation included, is
    logged with [name], the change it was told of, and stops neither the other
    callbacks nor the owner. The owner's next suspension still sees a
    cancellation of its own fiber. *)

val current : 'callback t -> 'callback list
(** The callbacks, latest addition first, for an owner that gives what a
    callback raises another meaning than {!notify} does. *)
