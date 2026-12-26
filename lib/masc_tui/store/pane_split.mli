(** How a tab is cut into its bar and its cards.

    The share a person gave a card with [{] and [}] counts in here, so a tab
    says only the share its cards start with: [beside] of the width, or on a
    narrow screen, where the first card stands over the second, [over] of the
    height. *)

open Masc_tui_core

type t = {
  bar : Rect.t;  (** The one row a tab writes its switches in. *)
  list : Rect.t;
  detail : Rect.t;
}

val under_bar : Rect.t -> Rect.t * Rect.t
(** The bar, and what it leaves. *)

val list_and_detail :
  bp:Masc_tui_ui.Layout.breakpoint ->
  beside:float ->
  over:float ->
  Rect.t ->
  Model.t ->
  Rect.t * Rect.t
(** Zoomed, the detail has the whole rect and the list none. *)

val tab :
  bp:Masc_tui_ui.Layout.breakpoint ->
  beside:float ->
  over:float ->
  Rect.t ->
  Model.t ->
  t
(** {!list_and_detail} under a bar. *)
