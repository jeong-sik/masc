(** A read-only study sheet. Turning a card over never submits an answer. *)
open Masc_tui_core
open Masc_tui_protocol

type section = Round | Review
type read = Idle | Reading | Changed
type page = Dormant | Loading | No_answers | Grades of Wire_study.report | Failed of Say.t
type t = {
  request : Wire_study.request;
  read : read;
  page : page;
  section : section;
  item : string option;
  revealed : bool;
  scroll : int;
}

val empty : t
val open_sheet : Wire_study.query -> t -> t * Wire_study.request
val refresh : t -> t * Wire_study.request option
val receive :
  generation:int -> (Wire_study.reply, Say.t) result -> t -> t * Wire_study.request option

type position = { index : int; count : int; card : Wire_study.card }
val current : t -> position option
val move : int -> t -> t
val toggle_section : t -> t
val turn_over : t -> t
val scroll_by : max_scroll:int -> int -> t -> t
