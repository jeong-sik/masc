(** Select company metrics for the visible rows. A measured amount keeps
    room for its age marker. Alerts take precedence over optional history
    and extra space for long names. *)

open Masc_tui_core
open Masc_tui_protocol

type column = { x : int; w : int }

type columns = {
  name : column;
  active : column;
  counts : column option;
  spark : column option;
  infra : column option;
  output : column;
}

val count_w : int
val output_label : Say.lang -> string

val plan :
  inner:Rect.t ->
  bp:Masc_tui_ui.Layout.breakpoint ->
  lang:Say.lang ->
  done_24h:(string -> int) option Lazy.t ->
  Keeper_companies.company_group list ->
  columns * (Keeper_companies.company_group * string) list
