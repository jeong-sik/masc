(** What is left of an account, as bars that stand under each other. *)

open Masc_tui_protocol

type t
(** Where the bars of one service stand. *)

val of_service : Screen_models_line.view -> Wire_models.service -> t

val slot : t -> int
(** The width of one window. *)

val between : int
(** Between two windows. *)

type windows =
  | Every
  | Not_used_up  (** Of a resting account: what is used up is why it rests. *)

val from_most :
  t -> Wire_models.account -> windows -> Screen_models_text.piece list list
(** The same bars with less and less said, down to nothing, so a line takes the
    first that fits it. *)
