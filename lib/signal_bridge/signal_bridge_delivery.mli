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

val passes : t -> bool
(** Whether one more signal passes now ({!Signal_flow_laws.spend}): 40 at once,
    then 20 a second. Says when signals begin to be turned away, and again only
    after the route was quiet. *)

type signal = Signal_triggers.Kind.t * (string * Yojson.Safe.t) list

val send : t -> signal -> (unit, string) result
(** Signs the signal and posts it once. Says what came of it. *)

val tell : t -> signal -> unit
(** The route goes on when masc refuses. *)

val pass : t -> signal -> unit
(** {!tell}, if it {!passes}. *)

type letter
(** A signal under the id that masc knows it by. *)

type content = New of signal | Again of letter

type 'about left = {
  refused : 'about list;  (** masc refused these, or they cannot be written. *)
  waiting : 'about list;
      (** masc did not answer the first of these, or no more signals pass
          (the limit of {!passes}). The others come after it. *)
  unanswered : letter option;
      (** The first of [waiting], when masc may have taken it without saying so.
          Sent {!Again}, it is the same signal to masc, and it stays here until
          masc says that it has it or that this signal will not do. *)
}

val offers : t -> ('about * content) list -> 'about left
(** For a route that tells again what masc did not take: offers the signals in
    their order, each with what it is about, and gives what is left of them.
    [offers t] says a trouble again only after a round without it. *)

val must : t -> signal -> unit
(** Raises [Failure] when masc refuses, for a source that says nothing twice. *)
