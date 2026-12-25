(** What a person types to find a model: words of its name, and after them how hard
    it reasons and how much it reads at once, as in [sol xhigh 180k]. *)

open Masc_tui_protocol

type t = {
  name : string;
  effort : Wire_models.effort option;
  size : string option;  (** As it was typed. {!tokens} reads it. *)
  doubtful : string list;
      (** The words of the name that a shorter reading takes for the effort or the
          size. *)
}

val whole : string -> t
(** All of it is the name. *)

val readings : string -> t * t list
(** The ways to read it, the longest name first: [max] and [1m] can also belong to a
    name. *)

val can_name : t -> string -> bool
(** Whether the {!doubtful} words are in the model's own name. An effort is only where
    it stands by itself, as in [claude-max]: the [max] of the service MiniMax and the
    [low] of SiliconFlow name no model. *)

val tokens : t -> int option
val text : t -> string
