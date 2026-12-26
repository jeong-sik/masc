(** The words of a server log or an event. The list, the detail, its scroll
    limit and the copy key read them here, so all of them hide the same
    secrets. *)

open Masc_tui_core

val level_badge : Masc_tui_protocol.Wire_infra.log_level -> string * Theme.status_token

val time_of_day : tz_offset_sec:int -> string -> string
(** [HH:MM:SS] of an RFC 3339 time, in the reader's zone. *)

val message : Infra_store.timeline_entry -> string

val copied : Infra_store.timeline_entry -> string
(** What the copy key takes: the message, and an event's detail under it. *)

val keeper_handle : Infra_store.timeline_entry -> string

type row =
  | Message of string
  | Field of Say.t * string
  | Blank
  | Section of Say.t
  | Attribute of Masc_tui_ui.Json_tree.line
  | Folded of int  (** This many attributes are not shown. *)
  | Detail of string

val rows :
  width:int -> fold:Model.fold_mode -> Infra_store.timeline_entry -> row list
(** The detail under its heading, a line each, for a pane of [width] columns.
    [Message] and [Detail] start two columns in. *)
