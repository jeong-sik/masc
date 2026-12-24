(** One signal sent to a listening route, to try it out. *)

val usage : string

val run : Eio_unix.Stdenv.base -> token:string option -> string list -> (unit, string) result
(** Reads and sends what the arguments of {!usage} say. The token is for a
    WebSocket. *)
