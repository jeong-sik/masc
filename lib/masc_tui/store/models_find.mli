(** The lines of the Models screen by their names, to go to one without walking there. *)

open Masc_tui_core
open Masc_tui_protocol

type line = {
  row : Models_rows.t;
  name : Say.t;
  kind : Say.t;  (** What it is, or where it stands: [Order], [main, number 2]. *)
  words : string list;  (** What else finds it: its service, the order it is in. *)
}

type t = {
  query : string;
  chosen : Models_rows.t option;
}

val row : line -> Models_rows.t

val lines : Wire_models.t -> query:string -> line list
(** What the typed words leave, also of what is folded away. Those that have the words in
    their name go first and the models of orders and jobs last, each in the order of the
    screen. A line that only folds others, or stands under a job in place of its models,
    is not among them. *)

val start : Wire_models.t -> t

val write : Wire_models.t -> (string -> string) -> t -> t
(** Starts again on the first line the new words leave. *)

val move : Wire_models.t -> int -> t -> t
val current : Wire_models.t -> t -> line option
