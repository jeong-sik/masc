(** One route's way to masc. *)

type t

val create : Eio_unix.Stdenv.base -> Signal_bridge_web.t -> Signal_bridge_config.route -> t

val env : t -> Eio_unix.Stdenv.base
val web : t -> Signal_bridge_web.t

val now : t -> int
(** Nanoseconds since the route was made, on a clock that does not go back. *)

val say : t -> ('a, unit, string, unit) format4 -> 'a
(** A line on the standard error output, with the route's id. *)

val troubles : t -> string option -> unit
(** For something that is tried again and again: says the trouble it is given,
    unless it was the last one too. [None] when there is none. *)

val admit : t -> bool
(** Whether one more signal passes now ({!Signal_flow_laws.spend}): 40 at once,
    then 20 a second. *)

type signal = Signal_triggers.Kind.t * (string * Yojson.Safe.t) list

val send : t -> signal -> (unit, string) result
(** Signs the signal and posts it once. Says what came of it. *)

val tell : t -> signal -> unit
(** The route goes on when masc refuses. *)

val must : t -> signal -> unit
(** Raises [Failure] when masc refuses: what the route looks at next would
    otherwise hide what was lost. *)
