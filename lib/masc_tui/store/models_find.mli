(** The lines of the Models screen by their names, to go to one without walking there, and
    the models that are called, to replace one of them everywhere. *)

open Masc_tui_core
open Masc_tui_protocol

type aim =
  | Go  (** To a line of the screen. *)
  | Replace  (** A model, wherever it is called. *)

type leads =
  | Goes_to of Models_rows.t
  | Replaces of { service : string; model : string }

type line = {
  leads : leads;
  name : Say.t;
  kind : Say.t;
      (** What it is, or where it stands: [Order], [main, number 2]. Of a model, whose it is
          and in how many places it is called. *)
}

type t = {
  aim : aim;
  query : string;
  chosen : leads option;
}

val leads : line -> leads

val lines : Wire_models.t -> t -> line list
(** What the typed words leave, also of what is folded away: first the lines that have
    them in their name, then those that have them in their kind, then those that need
    both, each in the order of the screen. A line that only folds others, or stands under
    a job in place of its models, is not among them. Models stand in the order in which the
    screen comes to them. *)

val start : Wire_models.t -> aim -> t

val write : Wire_models.t -> (string -> string) -> t -> t
(** Starts again on the first line the new words leave. *)

val move : Wire_models.t -> int -> t -> t
val current : Wire_models.t -> t -> line option

val follow : before:Wire_models.t -> after:Wire_models.t -> t -> t
(** When the settings are read again. *)
