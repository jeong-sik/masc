(** The madeof Lane Add-on worker. A Keeper hands it the question of a page and
    its facts ([madeof_ideas]). It has three ideas thought up and ranked through
    the exact outputs of its package, and keeps the best two
    ([madeof_ideas_read]). How a model is asked comes from the preset of the
    installation, or from the short example in the package. *)

type options

val usage : string
val options_of_args : string list -> (options, string) result

module Server (T : Mcp_protocol.Transport.S) : sig
  val run : options -> now:(unit -> float) -> transport:T.t -> (unit, string) result
  (** Answers until the transport closes, then closes its records. *)
end

val run : options -> Eio_unix.Stdenv.base -> unit
