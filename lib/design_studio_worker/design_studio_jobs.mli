(** Work that goes on when the call that asked for it has ended. How it ended
    waits here until somebody has heard it, and stays when it is final. *)

type 'a t

val create : sw:Eio.Switch.t -> is_final:('a -> bool) -> 'a t
(** The work ends with the switch. *)

val ask : 'a t -> string -> until:unit Eio.Promise.t Lazy.t -> (unit -> 'a) -> 'a option
(** How the work of this name ended. It is begun, unless it goes on already, has
    ended for good or without anybody hearing of it. [None]: it goes on after
    [until]. *)

type 'a state =
  | Goes_on
  | Ended of 'a

val state : 'a t -> string -> 'a state option
(** Without waiting, and without counting as somebody who heard it. *)

val is_final : 'a t -> 'a -> bool
(** Whether it stays, once heard. *)

val forget : 'a t -> string -> unit
(** For work whose result is written down somewhere else. Whoever waits for it
    hears it all the same. *)
