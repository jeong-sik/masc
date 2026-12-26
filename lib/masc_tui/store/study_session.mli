(** A read-only study sheet. Turning a card over never submits an answer. *)
open Masc_tui_core
open Masc_tui_protocol

type section = Round | Review
type read = Idle | Reading | Changed
type failure = Read_failed of Say.t | Access_changed of Say.t
type page = Dormant | Loading | No_answers | Grades of Wire_study.report | Failed of Say.t
type practice
type t = {
  request : Wire_study.request;
  read : read;
  page : page;
  section : section;
  item : string option;
  remembered : practice;
  revealed : bool;
  scroll : int;
}

val empty : t
val leave : t -> t
(** Forget the exercise while keeping the generation and last result for the footer. *)

val open_sheet : Wire_study.query -> t -> t * Wire_study.request
val refresh : t -> t * Wire_study.request option
val receive :
  generation:int -> (Wire_study.reply, failure) result -> t -> t * Wire_study.request option
  (** A change during a read is followed even when the lookup returns no
      worker or fails. A change of access stops reads immediately. *)

type position = { index : int; count : int; card : Wire_study.card }
val current : t -> position option
val completed : t -> int
val finished : t -> bool
val confirm : t -> t
(** Remember a revealed review card for this sheet only, or restart a finished exercise. *)

val move : int -> t -> t
val toggle_section : t -> t
(** Stay on the selected attempt when it is also in the other section.
    An amended or repeated item does not select the old answer. *)

val turn_over : t -> t
val scroll_by : max_scroll:int -> int -> t -> t
