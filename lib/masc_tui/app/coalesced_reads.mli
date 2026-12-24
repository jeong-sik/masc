(** One running read per key, with at most one more to run after it.

    A refresh asked for while the same read runs is not dropped and does not
    start a second request: the last one runs when the first ends. *)

type 'a t
type 'a slot

val create : unit -> 'a t

val admit : 'a t -> key:string -> 'a -> 'a slot option
(** [None] when the key is already running; the request then waits its turn. *)

val finish : 'a t -> 'a slot -> 'a option
(** Free the key and return the request that waited, if any. [None] after
    {!clear}. *)

val clear : 'a t -> unit
