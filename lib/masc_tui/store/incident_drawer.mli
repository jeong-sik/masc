(** What the drawer of incidents shows, and where.

    The screen draws from {!view}. How far the list slides and how far the
    detail scrolls are read from the same value. *)

open Masc_tui_core
open Masc_tui_protocol

val card : Rect.t -> Rect.t
(** The drawer over this part of the screen: at its right edge where that is at
    least 110 columns wide, else in its middle. *)

type inside = {
  bar : Rect.t;  (** One row, for the filter. *)
  body : Rect.t;
  pad_x : int;
}

val inside : Rect.t -> inside

val occurred_at : Health.incident -> string
(** In UTC, to the second. *)

type words =
  | Tree of { lead : string option; lines : Masc_tui_ui.Json_tree.line list }
      (** JSON, and what stood in front of it. *)
  | Prose of string
(** Without the secrets in it. *)

type detail = {
  heading : Rect.t;
  lead_line : Rect.t;  (** Empty without a lead or a second row. *)
  text : Rect.t;
  words : words;
}

type t =
  | Nothing
  | Browse of {
      list : Rect.t;
      rule : Rect.t;  (** Empty, like all of [detail], in a low drawer. *)
      incident : Health.incident;  (** The selected one. *)
      detail : detail;
    }
  | Whole of {
      incident : Health.incident;
      detail : detail;
      rule : Rect.t;
      logs : Rect.t;
      related : Wire_infra.system_log_entry list;
          (** The logs that name the Keeper or the sandbox; every log when the
              incident came from neither. *)
    }
  | Raw of { rect : Rect.t; lines : Masc_tui_ui.Json_tree.line list }

val view : Rect.t -> Model.t -> t
(** Inside the drawer's card. *)

val status_label : Health.incident_status -> Say.t

val detail_end : theme:Theme.t -> detail -> int
(** How far the text scrolls. In [Whole] the logs scroll from there on. *)

val list_rows : Model.t -> int
(** How many incidents the list shows at once; 0 without a list. *)

val max_scroll : Model.t -> int
