(** What a person types to find a model: words of its name, and after them how hard
    it reasons and how much it reads at once, as in [sol xhigh 180k]. *)

open Masc_tui_protocol

type t = {
  name : string;
  effort : Wire_models.effort option;
  size : string option;  (** As it was typed. {!tokens} reads it. *)
}

val whole : string -> t
(** All of it is the name. *)

val readings : string -> t * t list
(** The ways to read it, the longest name first: [max] and [1m] can also belong to a
    name. *)

val tokens : t -> int option
val text : t -> string
