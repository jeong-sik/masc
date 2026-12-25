(** Where a person is in the list of the Models screen.

    A line is kept as the thing it shows, never as a number: when the settings
    are read again another thing can stand there. When the thing is gone nothing
    is chosen, and the keys of a line wait until the person chooses again. *)

open Masc_tui_protocol

type t = {
  folds : Models_rows.folds;
  row : Models_rows.t option;  (** [None] when nothing is chosen. *)
  index : int;  (** Where [row] is, or was before it went. *)
}

val start : t

val rows : Wire_models.t -> t -> Models_rows.t list

val settle : before:Wire_models.t option -> Wire_models.t -> t -> t
(** On the same thing once the settings are read again. A thing that is folded
    away by now is unfolded. The first time there is a line, the person starts on
    the first order. *)

val stand_on : Wire_models.t -> Models_rows.spot -> t -> t
(** Stays where it is when there is no such line. *)

val move : Wire_models.t -> int -> t -> t

val jump : Wire_models.t -> int -> t -> t
(** To the first line so many parts of the screen on, going around. *)

val next : Wire_models.t -> Models_rows.spot list -> t -> t
(** To the first of these below the line that is chosen, going around. One that is
    folded away is unfolded. Stays where it is when there are none. *)

val passed : Wire_models.t -> Models_rows.spot list -> t -> int option * int
(** Which of these the chosen line is, from 1, and how many lines they are on. [None]
    when it is none of them. *)

val near : Wire_models.t -> t -> Models_rows.t option
(** The line that is chosen, or the one that took the place of a line that is
    gone. *)
