(** The steps of an order or a job, one under the other: the model, and what it does
    now. How each account of its service stands is said once, among the accounts. *)

open Masc_tui_protocol
open Masc_tui_store

type columns
(** Shared by every step of the screen, so they stand under each other. *)

val columns : Screen_models_line.view -> columns

val steps :
  Screen_models_line.view ->
  columns ->
  Wire_models_write.owner ->
  answers_now:Wire_models.position option ->
  is_awaited:bool ->
  Wire_models.step list ->
  Screen_models_line.line list
(** Of a list nobody waits on, only a later step that answers is worth
    saying: that is [is_awaited]. *)

val alone :
  Screen_models_line.view ->
  columns ->
  Models_rows.t ->
  answers_now:Wire_models.position option ->
  Wire_models.step ->
  Screen_models_line.line list
(** A step that is no list's, without a number. *)

val ink_of : Models_standing.tone -> Screen_models_text.ink
