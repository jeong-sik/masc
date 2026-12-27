(** What a design loses on its way into another format, or out of one. The
    engine lists it, so that nothing is left out in silence. *)

type outcome =
  | Approximated  (** It says nearly the same in another way. *)
  | Dropped
  | Frozen  (** It is there, and can no longer be changed by its name. *)

type t = {
  place : string;  (** The file or the format. *)
  what : string;
  outcome : outcome;
  say : string;  (** What is there instead, in a sentence. *)
}

val shape : t Argument_shape.t

val to_json : t -> Yojson.Safe.t

val lines : t list -> string list
(** For a Keeper. What is told alike of several things is told once. *)

val whole : t list -> string list
(** The same with every name, however many there are. *)
