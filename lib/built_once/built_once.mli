(** A value built at its first use and kept, for every domain and thread.

    [Lazy.force] raises [Lazy.Undefined] when two domains force one value at
    once, so tables were built while the program initialised, in every process
    that links them. Here the later caller waits for the first one's value. *)

type 'a t

val make : (unit -> 'a) -> 'a t
(** The function must not suspend an Eio fiber. When it raises, the caller gets
    the exception and the next caller runs it again. *)

val get : 'a t -> 'a
